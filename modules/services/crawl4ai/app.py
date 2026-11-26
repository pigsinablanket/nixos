"""crawl4ai-service: small FastAPI wrapper around crawl4ai's AsyncWebCrawler.

The crawler (and its headless browser) is started once at service startup
and reused across requests.

Configuration (environment variables):
  CRAWL4AI_HOST              bind address (default: 0.0.0.0)
  CRAWL4AI_PORT              port (default: 11500)
  CRAWL4AI_API_TOKEN         if set, /v1/* requires "Authorization: Bearer <token>"
  CRAWL4AI_MAX_CONCURRENT    max concurrent browser crawls (default: 4)
  CRAWL4AI_CRAWL_TIMEOUT     default per-crawl timeout, seconds (default: 60)
  CRAWL4AI_MAX_JOBS          max queued async jobs (default: 32)
  CRAWL4AI_BROWSER_EXTRA_ARGS  JSON list of extra chromium flags (default: [])

API:
  GET    /health            liveness + counters (no auth)
  POST   /v1/crawl          single crawl, waits for the result
  POST   /v1/jobs           batch crawl, returns 202 + job_id
  GET    /v1/jobs/{job_id}  job status + results
  DELETE /v1/jobs/{job_id}  drop a job (results are discarded)
"""

from __future__ import annotations

import asyncio
import json
import os
import time
import uuid
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from typing import Any, Optional

from fastapi import Depends, FastAPI, Header, HTTPException
from pydantic import BaseModel, Field, field_validator

from crawl4ai import AsyncWebCrawler, BrowserConfig, CacheMode, CrawlerRunConfig

HOST = os.environ.get("CRAWL4AI_HOST", "0.0.0.0")
PORT = int(os.environ.get("CRAWL4AI_PORT", "11500"))
API_TOKEN = os.environ.get("CRAWL4AI_API_TOKEN")
MAX_CONCURRENT = int(os.environ.get("CRAWL4AI_MAX_CONCURRENT", "4"))
CRAWL_TIMEOUT = float(os.environ.get("CRAWL4AI_CRAWL_TIMEOUT", "60"))
MAX_JOBS = int(os.environ.get("CRAWL4AI_MAX_JOBS", "32"))
JOB_TTL_S = 3600.0  # finished jobs are kept for 1 hour


# ---------------------------------------------------------------------------
# Models
# ---------------------------------------------------------------------------


class CrawlOptions(BaseModel):
    """Per-crawl options shared by the sync and async endpoints."""

    format: str = "markdown"  # markdown | html | raw
    timeout: Optional[float] = Field(
        default=None, gt=0, le=300, description="Overall per-crawl timeout (seconds)."
    )
    page_timeout: Optional[int] = Field(
        default=None, ge=1_000, le=300_000, description="Page load timeout (ms)."
    )
    wait_for: Optional[str] = Field(
        default=None, description="CSS selector to wait for before extracting."
    )
    wait_for_timeout: Optional[int] = Field(
        default=None, ge=0, le=60_000, description="Extra wait after load (ms)."
    )
    screenshot: bool = False
    scan_full_page: bool = False
    only_text: bool = False

    @field_validator("format")
    @classmethod
    def _check_format(cls, v: str) -> str:
        if v not in ("markdown", "html", "raw"):
            raise ValueError("format must be one of: markdown, html, raw")
        return v


class CrawlRequest(CrawlOptions):
    url: str

    @field_validator("url")
    @classmethod
    def _check_url(cls, v: str) -> str:
        if not v.startswith(("http://", "https://")):
            raise ValueError("url must start with http:// or https://")
        return v


class JobRequest(BaseModel):
    urls: list[str] = Field(min_length=1, max_length=500)
    options: CrawlOptions = Field(default_factory=CrawlOptions)

    @field_validator("urls")
    @classmethod
    def _check_urls(cls, v: list[str]) -> list[str]:
        for u in v:
            if not u.startswith(("http://", "https://")):
                raise ValueError(f"invalid url: {u!r}")
        return v


class CrawlResult(BaseModel):
    success: bool
    url: str
    status_code: Optional[int] = None
    redirected_url: Optional[str] = None
    content: Optional[str] = None
    screenshot: Optional[str] = Field(default=None, description="Base64-encoded PNG.")
    error: Optional[str] = None
    duration_s: float


# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------


@dataclass
class Job:
    job_id: str
    status: str = "queued"  # queued | running | done
    created: float = field(default_factory=time.time)
    results: list[CrawlResult] = field(default_factory=list)


class State:
    def __init__(self) -> None:
        self.crawler: Optional[AsyncWebCrawler] = None
        self.semaphore: Optional[asyncio.Semaphore] = None
        self.jobs: dict[str, Job] = {}
        self.active = 0
        self.total_crawls = 0


state = State()


# ---------------------------------------------------------------------------
# Auth
# ---------------------------------------------------------------------------


def require_auth(authorization: Optional[str] = Header(default=None)) -> None:
    if API_TOKEN is None:
        return
    if authorization != f"Bearer {API_TOKEN}":
        raise HTTPException(status_code=401, detail="invalid or missing bearer token")


# ---------------------------------------------------------------------------
# Crawl core
# ---------------------------------------------------------------------------


async def crawl_one(req: CrawlRequest) -> CrawlResult:
    assert state.crawler is not None and state.semaphore is not None
    overall = req.timeout or CRAWL_TIMEOUT
    run_config = CrawlerRunConfig(
        cache_mode=CacheMode.BYPASS,
        page_timeout=req.page_timeout or int(overall * 1000),
        wait_for=req.wait_for,
        wait_for_timeout=req.wait_for_timeout,
        screenshot=req.screenshot,
        scan_full_page=req.scan_full_page,
        only_text=req.only_text,
    )
    started = time.monotonic()
    async with state.semaphore:
        state.active += 1
        try:
            result = await asyncio.wait_for(
                state.crawler.arun(url=req.url, config=run_config),
                timeout=overall,
            )
        except asyncio.TimeoutError:
            return CrawlResult(
                success=False,
                url=req.url,
                error=f"timed out after {overall:g}s",
                duration_s=time.monotonic() - started,
            )
        except Exception as e:  # noqa: BLE001 - report any crawl failure to the caller
            return CrawlResult(
                success=False,
                url=req.url,
                error=f"{type(e).__name__}: {e}",
                duration_s=time.monotonic() - started,
            )
        finally:
            state.active -= 1
    state.total_crawls += 1

    if not result.success:
        return CrawlResult(
            success=False,
            url=result.url or req.url,
            status_code=result.status_code,
            error=result.error_message or "crawl failed",
            duration_s=time.monotonic() - started,
        )

    if req.format == "markdown":
        md = result.markdown
        content = md.raw_markdown if md is not None else None
    elif req.format == "html":
        content = result.cleaned_html or result.html
    else:  # raw
        content = result.html

    return CrawlResult(
        success=True,
        url=result.url or req.url,
        status_code=result.status_code,
        redirected_url=result.redirected_url,
        content=content,
        screenshot=result.screenshot if req.screenshot else None,
        duration_s=time.monotonic() - started,
    )


async def run_job(job: Job, urls: list[str], options: CrawlOptions) -> None:
    job.status = "running"
    try:
        for url in urls:
            req = CrawlRequest(url=url, **options.model_dump())
            job.results.append(await crawl_one(req))
    except Exception:  # noqa: BLE001 - job-level crash; keep partial results
        pass
    job.status = "done"


async def job_cleanup_loop() -> None:
    while True:
        await asyncio.sleep(300)
        now = time.time()
        stale = [jid for jid, j in state.jobs.items() if now - j.created > JOB_TTL_S]
        for jid in stale:
            del state.jobs[jid]


# ---------------------------------------------------------------------------
# App
# ---------------------------------------------------------------------------


@asynccontextmanager
async def lifespan(_: FastAPI):
    extra_args = json.loads(os.environ.get("CRAWL4AI_BROWSER_EXTRA_ARGS", "[]"))
    browser_config = BrowserConfig(
        headless=True,
        verbose=False,
        extra_args=extra_args,
    )
    state.crawler = AsyncWebCrawler(config=browser_config)
    await state.crawler.start()
    state.semaphore = asyncio.Semaphore(MAX_CONCURRENT)
    cleaner = asyncio.create_task(job_cleanup_loop())
    try:
        yield
    finally:
        cleaner.cancel()
        await state.crawler.close()


app = FastAPI(title="crawl4ai-service", version="0.1.0", lifespan=lifespan)


@app.get("/health")
async def health() -> dict[str, Any]:
    return {
        "ok": state.crawler is not None,
        "active_crawls": state.active,
        "max_concurrent": MAX_CONCURRENT,
        "queued_jobs": sum(1 for j in state.jobs.values() if j.status == "queued"),
        "total_crawls": state.total_crawls,
        "auth_required": API_TOKEN is not None,
    }


@app.post("/v1/crawl", response_model=CrawlResult, dependencies=[Depends(require_auth)])
async def crawl(req: CrawlRequest) -> CrawlResult:
    return await crawl_one(req)


@app.post("/v1/jobs", status_code=202, dependencies=[Depends(require_auth)])
async def create_job(req: JobRequest) -> dict[str, str]:
    queued = sum(1 for j in state.jobs.values() if j.status == "queued")
    if queued >= MAX_JOBS:
        raise HTTPException(status_code=429, detail=f"job queue full ({MAX_JOBS} queued)")
    job = Job(job_id=uuid.uuid4().hex[:12])
    state.jobs[job.job_id] = job
    asyncio.create_task(run_job(job, req.urls, req.options))
    return {"job_id": job.job_id}


@app.get("/v1/jobs/{job_id}", dependencies=[Depends(require_auth)])
async def get_job(job_id: str) -> dict[str, Any]:
    job = state.jobs.get(job_id)
    if job is None:
        raise HTTPException(status_code=404, detail="unknown job")
    return {
        "job_id": job.job_id,
        "status": job.status,
        "created": job.created,
        "results": [r.model_dump() for r in job.results],
    }


@app.delete("/v1/jobs/{job_id}", status_code=204, dependencies=[Depends(require_auth)])
async def delete_job(job_id: str) -> None:
    if job_id not in state.jobs:
        raise HTTPException(status_code=404, detail="unknown job")
    del state.jobs[job_id]


def main() -> None:
    import uvicorn

    uvicorn.run(app, host=HOST, port=PORT, log_level="info")

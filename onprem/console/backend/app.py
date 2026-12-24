"""SecurePipe console - read-only collector API. Bind 127.0.0.1 only; tokens never leave this process."""
import asyncio
import json
import time
from contextlib import asynccontextmanager

import httpx
from fastapi import FastAPI, HTTPException, Path, Query, Request
from fastapi.responses import JSONResponse, StreamingResponse
from fastapi.staticfiles import StaticFiles
from starlette.middleware.trustedhost import TrustedHostMiddleware

from . import audit, aws, logs
from .collector import Collector
from .config import DASH, load_settings

settings = load_settings()
collector = Collector(settings)


@asynccontextmanager
async def lifespan(_app):
    await collector.start()
    yield
    await collector.stop()


app = FastAPI(title="SecurePipe console", lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
app.add_middleware(TrustedHostMiddleware, allowed_hosts=["127.0.0.1", "localhost"])


@app.middleware("http")
async def cache_policy(request: Request, call_next):
    # hashed bundles may be cached forever; index.html must always be revalidated or a rebuilt UI never loads
    response = await call_next(request)
    path = request.url.path
    if path.startswith("/assets/"):
        response.headers["Cache-Control"] = "public, max-age=31536000, immutable"
    elif not path.startswith("/api/"):
        response.headers["Cache-Control"] = "no-cache"
    return response


@app.get("/api/state")
async def state():
    return collector.snapshot(full=True)


@app.get("/api/node/{node_id}")
async def node_detail(node_id: str):
    n = collector.node_detail(node_id)
    if n is None:
        raise HTTPException(status_code=404, detail="unknown node")
    return n


@app.exception_handler(logs.NotFound)
async def _not_found(_request, _exc):
    return JSONResponse({"detail": "Not found"}, status_code=404)


@app.exception_handler(httpx.HTTPError)
async def _source_error(_request, exc):
    code = getattr(getattr(exc, "response", None), "status_code", None)
    return JSONResponse({"detail": f"The source answered HTTP {code}" if code else f"The source did not answer ({type(exc).__name__})"},
                        status_code=502)


@app.get("/api/pipelines")
async def list_pipelines(n: int = Query(50, ge=1, le=100), status: str = Query("", pattern="^(success|failed|running)?$")):
    return await logs.pipelines(collector, n, status)


@app.get("/api/pipelines/{pid}")
async def get_pipeline(pid: int = Path(ge=1)):
    return await logs.pipeline(collector, pid)


@app.get("/api/jobs/{jid}")
async def get_job(jid: int = Path(ge=1)):
    return await logs.job(collector, jid)


@app.get("/api/jobs/{jid}/log")
async def get_job_log(jid: int = Path(ge=1)):
    return await logs.job_log(collector, jid)


@app.get("/api/incidents/{iid}/notes")
async def get_incident_notes(iid: int = Path(ge=1)):
    return await logs.incident_notes(collector, iid)


@app.get("/api/aws")
async def get_aws(days: int = Query(1, ge=1, le=30)):
    # read only, and only while the AWS page is open; AWS errors come back inside the answer, per part
    return await aws.view(days)


@app.get("/api/audit")
async def get_audit():
    # read only: the Vault audit log and the refused-push log, through Docker GET
    return await audit.audit(collector)


@app.get("/api/alerts")
async def get_alerts():
    # read only: Prometheus alert rules, now and the last 7 days
    return await audit.alerts(collector)


@app.get("/api/services/{node_id}/log")
async def get_service_log(node_id: str, source: str = "", tail: int = Query(500, ge=10, le=5000)):
    return await logs.service_log(collector, node_id, source, tail)


STREAM_LIFETIME_S = 30


@app.get("/api/stream")
async def stream(request: Request):
    # streams end after 30 s and EventSource reconnects (retry 1.5 s): an open-ended stream blocks uvicorn's
    # graceful shutdown/reload forever ("Waiting for connections to close")
    async def gen():
        seen = -1
        end = time.monotonic() + STREAM_LIFETIME_S
        yield "retry: 1500\n\n"
        while time.monotonic() < end and not await request.is_disconnected():
            if collector.version != seen:
                seen = collector.version
                yield f"event: state\nid: {seen}\ndata: {json.dumps(collector.snapshot(full=False))}\n\n"
            try:
                await asyncio.wait_for(collector.wait_change(seen), timeout=min(10, max(0.1, end - time.monotonic())))
            except asyncio.TimeoutError:
                yield ": keepalive\n\n"

    return StreamingResponse(gen(), media_type="text/event-stream",
                             headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})


_dist = DASH / "frontend" / "dist"
if _dist.is_dir():
    app.mount("/", StaticFiles(directory=_dist, html=True), name="ui")

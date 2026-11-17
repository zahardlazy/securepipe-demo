"""SecurePipe Flow Monitor - read-only collector API. Bind 127.0.0.1 only; tokens never leave this process."""
import asyncio
import json
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import StreamingResponse
from fastapi.staticfiles import StaticFiles
from starlette.middleware.trustedhost import TrustedHostMiddleware

from .collector import Collector
from .config import DASH, load_settings

settings = load_settings()
collector = Collector(settings)


@asynccontextmanager
async def lifespan(_app):
    await collector.start()
    yield
    await collector.stop()


app = FastAPI(title="SecurePipe Flow Monitor", lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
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

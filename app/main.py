"""Chat gateway: queues requests in front of Ollama and streams the answers."""

import asyncio
import json
import logging
import secrets
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Literal

import httpx
from fastapi import Depends, FastAPI, Header, HTTPException, Request, Response
from fastapi.responses import FileResponse, StreamingResponse
from prometheus_client import (
    CONTENT_TYPE_LATEST,
    CollectorRegistry,
    Counter,
    Gauge,
    Histogram,
    generate_latest,
)
from pydantic import BaseModel, Field

from config import Settings

log = logging.getLogger("uvicorn.error")
INDEX = Path(__file__).parent / "static" / "index.html"
# Answers are longer than the limit on user input, so history gets its own cap.
MAX_ANSWER_CHARS = 8000
SECONDS_BUCKETS = (0.25, 0.5, 1, 2, 4, 8, 15, 30, 60, 120)


class Message(BaseModel):
    role: Literal["user", "assistant"]
    content: str = Field(min_length=1, max_length=MAX_ANSWER_CHARS)


class ChatRequest(BaseModel):
    messages: list[Message] = Field(min_length=1)
    temperature: float | None = Field(default=None, ge=0, le=2)


class Metrics:
    def __init__(self) -> None:
        self.registry = CollectorRegistry()
        r = self.registry
        self.requests = Counter(
            "http_requests_total", "Requests by route and status", ["route", "status"], registry=r
        )
        self.first_token = Histogram(
            "chat_time_to_first_token_seconds",
            "Time from request to first token, including queue wait",
            buckets=SECONDS_BUCKETS,
            registry=r,
        )
        self.duration = Histogram(
            "chat_duration_seconds",
            "Total time of a chat request",
            buckets=SECONDS_BUCKETS,
            registry=r,
        )
        self.tokens = Counter("chat_tokens_total", "Tokens generated", registry=r)
        self.queue_depth = Gauge("queue_depth", "Requests waiting for a slot", registry=r)
        self.inflight = Gauge("inflight_generations", "Generations running", registry=r)


class Slot:
    """A place in the queue, then one of the running slots."""

    def __init__(self, queue: "Queue") -> None:
        self.queue = queue
        self.running = False
        self.released = False

    async def acquire(self) -> None:
        await self.queue.semaphore.acquire()
        self.running = True
        self.queue.metrics.inflight.inc()
        self.queue.metrics.queue_depth.set(self.queue.waiting())

    def release(self) -> None:
        if self.released:
            return
        self.released = True
        self.queue.admitted -= 1
        if self.running:
            self.queue.semaphore.release()
            self.queue.metrics.inflight.dec()
        self.queue.metrics.queue_depth.set(self.queue.waiting())


class Queue:
    """Lets max_concurrent requests run and max_queue more wait."""

    def __init__(self, settings: Settings, metrics: Metrics) -> None:
        self.running_limit = settings.max_concurrent
        self.limit = settings.max_concurrent + settings.max_queue
        self.semaphore = asyncio.Semaphore(settings.max_concurrent)
        self.metrics = metrics
        self.admitted = 0

    def waiting(self) -> int:
        return max(0, self.admitted - self.running_limit)

    def admit(self) -> Slot | None:
        if self.admitted >= self.limit:
            return None
        self.admitted += 1
        self.metrics.queue_depth.set(self.waiting())
        return Slot(self)


class SlotStreamingResponse(StreamingResponse):
    """Frees the slot however the response ends, even if the stream never started."""

    def __init__(self, content, slot: Slot, **kwargs) -> None:
        super().__init__(content, **kwargs)
        self.slot = slot

    async def __call__(self, scope, receive, send) -> None:
        try:
            await super().__call__(scope, receive, send)
        finally:
            self.slot.release()


def sse(data: dict, event: str | None = None) -> str:
    prefix = f"event: {event}\n" if event else ""
    return f"{prefix}data: {json.dumps(data)}\n\n"


def create_app(
    settings: Settings | None = None, transport: httpx.AsyncBaseTransport | None = None
) -> FastAPI:
    settings = settings or Settings.from_env()
    metrics = Metrics()
    queue = Queue(settings, metrics)
    ollama = httpx.AsyncClient(
        base_url=settings.ollama_url,
        transport=transport,
        timeout=httpx.Timeout(settings.request_timeout, connect=5),
    )

    @asynccontextmanager
    async def lifespan(_: FastAPI):
        yield
        await ollama.aclose()

    app = FastAPI(title="chat-gateway", lifespan=lifespan, docs_url=None, redoc_url=None)

    @app.middleware("http")
    async def count_requests(request: Request, call_next):
        response = await call_next(request)
        route = request.scope.get("route")
        # Unknown paths share one label, so scanners cannot create endless series.
        metrics.requests.labels(getattr(route, "path", "unmatched"), response.status_code).inc()
        return response

    def require_key(x_api_key: str = Header(default="")) -> None:
        if settings.api_key and not secrets.compare_digest(
            x_api_key.encode(), settings.api_key.encode()
        ):
            raise HTTPException(401, "Missing or wrong API key")

    async def model_available() -> bool:
        """True if Ollama lists the model. Raises HTTPError if Ollama does not answer."""
        response = await ollama.get("/api/tags", timeout=5)
        response.raise_for_status()
        return any(m.get("name") == settings.model for m in response.json().get("models", []))

    @app.get("/")
    async def index():
        return FileResponse(INDEX)

    @app.get("/healthz")
    async def healthz():
        return {"status": "ok"}

    @app.get("/readyz")
    async def readyz():
        try:
            if await model_available():
                return {"status": "ready"}
        except (httpx.HTTPError, ValueError):
            raise HTTPException(503, "Ollama is unavailable") from None
        raise HTTPException(503, f"Model {settings.model} is not downloaded")

    @app.get("/metrics")
    async def prometheus_metrics():
        return Response(generate_latest(metrics.registry), media_type=CONTENT_TYPE_LATEST)

    @app.get("/api/models")
    async def models():
        return {"model": settings.model}

    def check_limits(body: ChatRequest) -> None:
        if body.messages[-1].role != "user":
            raise HTTPException(422, "The last message must be from the user")
        if len(body.messages) > settings.max_history_turns * 2 + 1:
            raise HTTPException(422, f"History is limited to {settings.max_history_turns} turns")
        if any(
            m.role == "user" and len(m.content) > settings.max_message_chars for m in body.messages
        ):
            raise HTTPException(
                422, f"Messages are limited to {settings.max_message_chars} characters"
            )

    async def generate(body: ChatRequest, slot: Slot):
        started = time.monotonic()
        options = {"num_predict": settings.num_predict}
        if body.temperature is not None:
            options["temperature"] = body.temperature
        payload = {
            "model": settings.model,
            "messages": [m.model_dump() for m in body.messages],
            "stream": True,
            "options": options,
        }
        first = True
        try:
            await slot.acquire()
            async with asyncio.timeout(settings.request_timeout):
                async with ollama.stream("POST", "/api/chat", json=payload) as upstream:
                    upstream.raise_for_status()
                    async for line in upstream.aiter_lines():
                        if not line:
                            continue
                        chunk = json.loads(line)
                        if "error" in chunk:
                            raise ValueError(chunk["error"])
                        token = chunk.get("message", {}).get("content", "")
                        if token:
                            if first:
                                metrics.first_token.observe(time.monotonic() - started)
                                first = False
                            yield sse({"token": token})
                        if chunk.get("done"):
                            count = chunk.get("eval_count", 0)
                            metrics.tokens.inc(count)
                            seconds = round(time.monotonic() - started, 2)
                            yield sse({"tokens": count, "duration_s": seconds}, "done")
                            return
                    raise ValueError("Ollama closed the stream early")
        except TimeoutError:
            yield sse({"message": "The answer took too long"}, "error")
        except (httpx.HTTPError, ValueError):
            log.exception("Generation failed")
            yield sse({"message": "The model is unavailable"}, "error")
        finally:
            metrics.duration.observe(time.monotonic() - started)
            slot.release()

    @app.post("/api/chat", dependencies=[Depends(require_key)])
    async def chat(body: ChatRequest):
        check_limits(body)
        # Checked before streaming starts, while a 503 can still be sent.
        try:
            available = await model_available()
        except (httpx.HTTPError, ValueError):
            available = False
        if not available:
            raise HTTPException(503, "The model is unavailable")
        slot = queue.admit()
        if slot is None:
            raise HTTPException(
                429,
                "The queue is full, try again shortly",
                headers={"Retry-After": str(settings.retry_after)},
            )
        return SlotStreamingResponse(
            generate(body, slot),
            slot,
            media_type="text/event-stream",
            headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
        )

    return app


app = create_app()

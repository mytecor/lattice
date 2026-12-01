"""Loopback GLiNER2.5 inference behind the gateway's Chat Completions API."""

import argparse
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import logging
from pathlib import Path
from threading import Lock
from time import monotonic, time
from uuid import uuid4

MODEL = "fastino/gliner2.5-multi-v1"
MAX_BODY = 64 * 1024
MAX_TOKENS = 512
FIELDS = {"model", "messages", "schema", "stream", "threshold", "include_confidence", "include_spans"}


class RequestError(Exception):
    def __init__(self, status, code, message):
        super().__init__(message)
        self.status = status
        self.code = code


def invalid(message):
    return RequestError(HTTPStatus.BAD_REQUEST, "invalid_request", message)


def parse_request(data):
    if not isinstance(data, dict):
        raise invalid("Expected a JSON object.")
    if set(data) - FIELDS:
        raise invalid("Unsupported request field.")
    if data.get("model") != MODEL:
        raise RequestError(HTTPStatus.NOT_FOUND, "model_not_found", "Unknown model.")
    if data.get("stream", False) is not False:
        raise invalid("Streaming is unsupported.")
    messages = data.get("messages")
    if not isinstance(messages, list) or len(messages) != 1 or not isinstance(messages[0], dict):
        raise invalid("Expected exactly one user message.")
    message = messages[0]
    text = message.get("content")
    if set(message) != {"role", "content"} or message["role"] != "user" or not isinstance(text, str) or not text.strip():
        raise invalid("Expected a nonempty user message with text content.")
    schema = data.get("schema")
    if not isinstance(schema, dict) or not schema:
        raise invalid("Expected a nonempty GLiNER schema.")
    threshold = data.get("threshold", 0.5)
    if isinstance(threshold, bool) or not isinstance(threshold, (int, float)) or not 0 <= threshold <= 1:
        raise invalid("Threshold must be between zero and one.")
    options = {"threshold": threshold}
    for field in ("include_confidence", "include_spans"):
        value = data.get(field, False)
        if not isinstance(value, bool):
            raise invalid(f"{field} must be a boolean.")
        options[field] = value
    return text, schema, options


class Extractor:
    def __init__(self, checkpoint, encoder, threads):
        import numpy as np
        import openvino as ov
        import torch
        from gliner2 import AutoExtractor, Schema

        torch.set_num_threads(threads)
        torch.set_num_interop_threads(1)
        self.np = np
        self.torch = torch
        self.schema = Schema
        self.model = AutoExtractor.from_pretrained(str(checkpoint), map_location="cpu", local_files_only=True)
        self.model.float().eval()
        self.model.encoder = None

        self.core = ov.Core()
        graph = self.core.read_model(encoder)
        graph.reshape({name: ov.PartialShape([1, ov.Dimension(1, MAX_TOKENS)])
                       for name in ("input_ids", "attention_mask")})
        self.encoder = self.core.compile_model(
            graph, "GPU", {"PERFORMANCE_HINT": "LATENCY", "INFERENCE_PRECISION_HINT": "f32"}
        )
        devices = self.encoder.get_property("EXECUTION_DEVICES")
        if devices != ["GPU.0"]:
            raise RuntimeError(f"Expected Intel GPU.0, got {devices}")
        logging.info("encoder ready on %s", devices[0])

    def extract(self, text, schema_data, options):
        try:
            schema = self.schema.from_dict(schema_data)
            if not schema.build():
                raise ValueError("empty schema")
            row = self.model.processor.transform_record(text, schema)
        except (TypeError, ValueError, OverflowError) as exc:
            raise invalid("Invalid GLiNER schema or text.") from exc

        tokens = len(row.input_ids)
        if tokens > MAX_TOKENS:
            raise RequestError(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, "input_too_long",
                               "Text and schema exceed 512 encoder tokens.")
        ids = self.np.asarray(row.input_ids, dtype=self.np.int64)[None, :]
        hidden = self.encoder({"input_ids": ids, "attention_mask": self.np.ones_like(ids)})[0][0]
        with self.torch.inference_mode():
            return self.model.batch_extract(
                [text], schema, batch_size=1, hidden_states=[self.torch.from_numpy(hidden)], **options
            )[0]


class Server(ThreadingHTTPServer):
    def __init__(self, port, extractor):
        self.extractor = extractor
        self.busy = Lock()
        super().__init__(("127.0.0.1", port), Handler)

    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(35)
        return connection, address


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def send_json(self, status, value):
        payload = json.dumps(value, ensure_ascii=True, allow_nan=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def send_failure(self, error):
        kind = "server_error" if error.status >= 500 else "invalid_request_error"
        self.send_json(error.status, {"error": {"message": str(error), "type": kind, "code": error.code}})

    def do_GET(self):
        if self.path == "/health":
            self.send_json(200, {"status": "ok"})
        elif self.path == "/v1/models":
            self.send_json(200, {"object": "list", "data": [
                {"id": MODEL, "object": "model", "created": 0, "owned_by": "fastino"},
            ]})
        else:
            self.send_failure(RequestError(HTTPStatus.NOT_FOUND, "not_found", "Unknown endpoint."))

    def request_data(self):
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError as exc:
            raise invalid("Content-Length is required.") from exc
        if length < 1 or self.headers.get("Transfer-Encoding"):
            raise invalid("Expected a JSON body.")
        if length > MAX_BODY:
            raise RequestError(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, "request_too_large",
                               "Request body exceeds 64 KiB.")
        try:
            return parse_request(json.loads(self.rfile.read(length)))
        except (ValueError, RecursionError) as exc:
            raise invalid("Invalid JSON body.") from exc

    def do_POST(self):
        started = monotonic()
        status = HTTPStatus.OK
        try:
            if self.path != "/v1/chat/completions":
                raise RequestError(HTTPStatus.NOT_FOUND, "not_found", "Unknown endpoint.")
            text, schema, options = self.request_data()
            if not self.server.busy.acquire(blocking=False):
                raise RequestError(HTTPStatus.TOO_MANY_REQUESTS, "busy", "GLiNER is busy.")
            try:
                result = self.server.extractor.extract(text, schema, options)
                content = json.dumps(result, ensure_ascii=False, allow_nan=False)
            finally:
                self.server.busy.release()
        except RequestError as exc:
            status = exc.status
            self.send_failure(exc)
        except TimeoutError:
            status = HTTPStatus.REQUEST_TIMEOUT
            self.send_failure(RequestError(status, "request_timeout", "Timed out reading request."))
        except Exception as exc:
            logging.error("inference failed (%s)", type(exc).__name__)
            status = HTTPStatus.INTERNAL_SERVER_ERROR
            self.send_failure(RequestError(status, "inference_failed", "GLiNER inference failed."))
        else:
            self.send_json(status, {
                "id": f"chatcmpl-{uuid4().hex}", "object": "chat.completion",
                "model": MODEL, "created": int(time()),
                "choices": [{"index": 0, "finish_reason": "stop",
                             "message": {"role": "assistant", "content": content}}],
            })
        finally:
            logging.info("chat status=%d duration_ms=%.1f", status, (monotonic() - started) * 1000)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--threads", type=int, default=2)
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--encoder", type=Path, required=True)
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    with Server(args.port, Extractor(args.checkpoint, args.encoder, args.threads)) as server:
        server.serve_forever()


if __name__ == "__main__":
    main()

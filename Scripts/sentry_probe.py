"""Collect a CI-only Cocoa SDK smoke on loopback, without a real DSN or app launch."""
import gzip
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
from threading import Thread


class Receiver(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.headers.get("Content-Encoding") == "gzip":
            body = gzip.decompress(body)
        # The envelope header and HTTP headers can contain transport metadata.
        # Never save them, even for a synthetic loopback connection.
        _, body = body.split(b"\n", 1)
        while body:
            header, body = body.split(b"\n", 1)
            item = json.loads(header)
            length = item["length"]
            self.server.items.append((item["type"], json.loads(body[:length])))
            body = body[length:].lstrip(b"\n")
        self.send_response(200)
        self.end_headers()


def receipt(items, release):
    output = {}
    for kind, item in items:
        if "PRIVATE_CANARY" in json.dumps(item):
            raise ValueError("Privacy canary reached SDK transport")
        if kind == "session":
            if item["attrs"]["release"] != release or item["attrs"]["environment"] != "staging":
                raise ValueError("Unexpected session metadata")
            # A session's distinct installation ID never belongs in the receipt.
            key = "session_" + item["status"]
            if key == "session_ok" and not item.get("init"):
                continue
            output[key] = {
                k: item[k] for k in ("sid", "started", "timestamp", "status", "errors", "init",
                                     "seq", "duration", "attrs") if k in item
            }
        elif kind in ("event", "transaction"):
            if (item["environment"] != "staging" or item["release"] != release
                    or item["tags"].get("sentry_test") != "true"
                    or any(item.get(k) for k in ("user", "request", "breadcrumbs", "server_name",
                                                 "message", "extra", "spans", "threads"))):
                raise ValueError("Unexpected SDK event metadata")
            output[kind] = {k: item[k] for k in (
                "event_id", "type", "platform", "environment", "release", "timestamp", "start_timestamp",
                "tags", "exception", "level", "transaction", "fingerprint", "sdk"
            ) if k in item}
            if kind == "transaction":
                trace = item["contexts"]["trace"]
                output[kind]["contexts"] = {"trace": {k: trace[k] for k in ("trace_id", "span_id", "op")}}
    if not {"event", "transaction", "session_ok", "session_exited"} <= output.keys():
        raise ValueError(f"Incomplete SDK probe, received {sorted(output.keys())}")
    if (output["event"]["exception"]["values"][0]["type"] != "MiniToolsSDKSmoke"
            or output["transaction"]["transaction"] != "ClipboardProcessing"
            or output["session_ok"]["sid"] != output["session_exited"]["sid"]):
        raise ValueError("Unexpected SDK smoke identity")
    return output


def main():
    version = plistlib.loads(Path("Support/Info.plist").read_bytes())["CFBundleShortVersionString"]
    release = f"com.omzcj.minitools@{version}-ci.{os.environ['SOURCE_SHA'][:12]}"
    with HTTPServer(("127.0.0.1", 0), Receiver) as server, tempfile.TemporaryDirectory() as cache:
        server.items = []
        Thread(target=server.serve_forever, daemon=True).start()
        env = dict(os.environ, MINITOOLS_PROBE_CACHE=cache, MINITOOLS_PROBE_RELEASE=release,
                   MINITOOLS_PROBE_PORT=str(server.server_port))
        subprocess.run(["swift", "test", *sys.argv[1:], "--skip-build", "--filter", "SentryConfigurationTests.testSDKProbe"],
                       env=env, check=True, timeout=90)
        server.shutdown()
        result = receipt(server.items, release)
    Path("dist/probe").mkdir(parents=True, exist_ok=True)
    Path("dist/probe/sdk.json").write_text(json.dumps(result, sort_keys=True) + "\n")
    print(f"Verified staging SDK event, session and transaction for {release}")


if __name__ == "__main__":
    main()

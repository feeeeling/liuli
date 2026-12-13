"""Run the real Swift client against local, credential-free fixtures."""
import http.server
import json
import os
import socket
from pathlib import Path
import subprocess
import tempfile
import threading


class Service(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        status = 200
        data = ""
        if self.path == "/v1/task":
            data = 'event: delta\r\ndata: {"text":"你"}\r\n\r\n'
            data += {
                "invalid": "event: done\ndata: invalid\n\n",
                "error": 'event: error\ndata: {"message":"failed"}\n\n',
                "empty": "event: done\ndata: {}\n\n",
                "truncated": "",
                "good": 'event: done\ndata: {"text":"你好"}',
            }[body["text"]]
        elif self.path == "/v1/auth/login":
            assert "apiKey" not in body
            data = 'event: progress\ndata: {}\n\n'
            if body["providerId"] != "truncated":
                data += 'event: done\ndata: {"providerId":"good"}\n\n'
        else:
            status, data = 500, '{"error":"test"}'
        self.send_response(status)
        self.send_header("Content-Type", "text/event-stream" if status == 200 else "application/json")
        self.end_headers()
        self.wfile.write(data.encode())


with tempfile.TemporaryDirectory() as tmp, http.server.HTTPServer(("127.0.0.1", 0), Service) as server:
    base = Path(tmp)
    exe = base / "mac-regression"
    sources = ["DaemonClient", "DaemonProcess", "HistoryStore", "OCRCopy", "Types", "ProxyDiscovery"]
    subprocess.run(["swiftc", "-swift-version", "6", *[f"app/Sources/{s}.swift" for s in sources],
                    "scripts/tests/MacRegression.swift", "-o", exe], check=True)
    (base / "index.mjs").write_text("""
import http from 'node:http';
import fs from 'node:fs';
const server = http.createServer((req, res) => {
  if (req.headers.authorization !== 'Bearer ' + process.env.LIULI_TOKEN) res.writeHead(401);
  res.end(JSON.stringify({ok:true, model:'fixture', provider:String(server.address().port)}));
});
server.listen(Number(process.env.LIULI_PORT), '127.0.0.1', () => {
  fs.writeFileSync(process.env.LIULI_READY_FILE, server.address().port + '\\n');
});
""")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    env = dict(PATH=os.environ["PATH"], HOME=tmp, LIULI_LOG_DIR=tmp, LIULI_DAEMON_DIR=tmp, LIULI_PORT="0")
    subprocess.run([exe, tmp, "http://127.0.0.1:%d" % server.server_port], env=env, timeout=45, check=True)
    env["LIULI_PORT"] = str(server.server_port)
    subprocess.run([exe, tmp, "occupied"], env=env, timeout=12, check=True)
    with socket.create_connection(server.server_address, timeout=2):
        pass
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        env["LIULI_PORT"] = str(probe.getsockname()[1])
    subprocess.run([exe, tmp, "custom"], env=env, timeout=25, check=True)
    server.shutdown()

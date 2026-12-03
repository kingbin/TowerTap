"""Local Tablo commercial detection. Persistent state contains timestamps only."""
import hashlib
import ipaddress
import json
import math
import os
import re
import subprocess
import tempfile
import threading
import time
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

APP = Path(__file__).resolve().parent
RECORDING_PATH = re.compile(r"/recordings/(series/episodes|movies/airings|sports/events|programs/airings)/[0-9]{1,12}")
JOB_ID = re.compile(r"[a-f0-9]{24}")
BYTE_RANGE = re.compile(r"#EXT-X-BYTERANGE:([0-9]{1,12})(?:@([0-9]{1,12}))?")
MAX_MANIFEST_BYTES = 2 * 1024 * 1024


class AnalysisError(ValueError):
    pass


def recording_path(value):
    if not isinstance(value, str) or not RECORDING_PATH.fullmatch(value):
        raise AnalysisError("Select a valid Tablo recording path.")
    return value


def dvr_url(value, host, base=None):
    if not isinstance(value, str) or any(ord(char) < 33 for char in value):
        raise AnalysisError("The Tablo returned an invalid playback URL.")
    absolute = urljoin(base, value) if base else value
    url = urlsplit(absolute)
    if (url.scheme != "http" or url.hostname != host or url.port not in (None, 80, 8885)
            or url.username is not None or url.password is not None or url.fragment):
        raise AnalysisError("The playback URL is outside the configured Tablo.")
    return absolute


def media_plan(manifest, url, host):
    """Convert a clear, completed MPEG-TS byte-range playlist into local media references."""
    lines = [line.strip() for line in manifest.splitlines() if line.strip()]
    if not lines or lines[0] != "#EXTM3U" or lines[-1] != "#EXT-X-ENDLIST":
        raise AnalysisError("Only completed HLS recordings can be analyzed.")

    output, assets = ["#EXTM3U"], {}
    length, previous_uri, previous_end = None, None, 0
    duration, segment_duration = 0.0, None
    for line in lines[1:-1]:
        if line.startswith("#EXTINF:"):
            if segment_duration is not None:
                raise AnalysisError("A recording segment was missing from the playlist.")
            segment_duration = float(line.split(":", 1)[1].split(",", 1)[0])
            if not math.isfinite(segment_duration) or segment_duration <= 0:
                raise AnalysisError("A recording segment has an invalid duration.")
            output.append(f"#EXTINF:{segment_duration},")
        elif match := BYTE_RANGE.fullmatch(line):
            length, offset = int(match[1]), int(match[2]) if match[2] is not None else None
        elif line.startswith(("#EXT-X-VERSION:", "#EXT-X-TARGETDURATION:", "#EXT-X-MEDIA-SEQUENCE:")):
            key, value = line.split(":", 1)
            if not value.isascii() or not value.isdigit():
                raise AnalysisError("The recording playlist contains invalid timing metadata.")
            output.append(f"{key}:{value}")
        elif line.startswith(("#EXT-X-KEY", "#EXT-X-MAP", "#EXT-X-DISCONTINUITY", "#EXT-X-GAP")):
            raise AnalysisError("This recording uses an HLS feature not supported by the prototype.")
        elif not line.startswith("#"):
            uri = dvr_url(line, host, url)
            if not length or segment_duration is None or (offset is None and uri != previous_uri):
                raise AnalysisError("This recording does not match the Tablo byte-range format.")
            start = previous_end if offset is None else offset
            end = start + length
            filename, existing_end = assets.get(uri, (f"media-{len(assets)}.ts", 0))
            if start != existing_end:
                raise AnalysisError("The recording contains non-contiguous media ranges.")
            assets[uri] = filename, end
            output.extend((f"#EXT-X-BYTERANGE:{length}@{start}", filename))
            duration += segment_duration
            length, segment_duration, previous_uri, previous_end = None, None, uri, end

    if not assets or segment_duration is not None:
        raise AnalysisError("The recording playlist contains no complete media segments.")
    return "\n".join([*output, "#EXT-X-ENDLIST", ""]), assets, duration


def parse_edl(raw, duration):
    marks = []
    previous_end = 0.0
    for line in raw.splitlines():
        if not line.strip():
            continue
        fields = line.split()
        if len(fields) != 3 or fields[2] != "3":
            raise AnalysisError("The detector returned an invalid commercial mark.")
        start, end = map(float, fields[:2])
        if (not math.isfinite(start) or not math.isfinite(end)
                or not previous_end <= start < end or start >= duration):
            raise AnalysisError("The detector returned an overlapping or out-of-range mark.")
        end = min(end, duration)
        marks.append({"id": len(marks) + 1, "start_seconds": start, "end_seconds": end})
        previous_end = end
    return marks


class NoRedirects(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Tablo:
    def __init__(self, host):
        address = ipaddress.IPv4Address(host)
        private = ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")
        if not any(address in ipaddress.IPv4Network(network) for network in private):
            raise AnalysisError("TABLO_HOST must be a private IPv4 address.")
        self.host = str(address)
        self.origin = f"http://{self.host}:8885"
        self.client = build_opener(ProxyHandler({}), NoRedirects())

    def open(self, url, **params):
        return self.client.open(Request(dvr_url(url, self.host), **params), timeout=20)

    def small_response(self, url, **params):
        with self.open(url, **params) as response:
            data = response.read(MAX_MANIFEST_BYTES + 1)
        if len(data) > MAX_MANIFEST_BYTES:
            raise AnalysisError("The Tablo response exceeds the metadata size limit.")
        return data

    def json(self, path, **params):
        return json.loads(self.small_response(self.origin + path, **params))

    def recordings(self):
        paths = [p for p in self.json("/recordings/airings") if RECORDING_PATH.fullmatch(p)][:36]
        if not paths:
            return []
        details = self.json("/batch", data=json.dumps(paths).encode(),
                            headers={"Content-Type": "application/json"})
        return [self.describe(path, details[path]) for path in paths
                if details.get(path) and details[path].get("video_details", {}).get("state") == "finished"]

    @staticmethod
    def describe(path, metadata):
        video = metadata.get("video_details", {})
        airing = metadata.get("airing_details", {})
        episode = metadata.get("episode") or {}
        show = airing.get("show_title") or "Recording"
        title = episode.get("title")
        return {"path": path, "title": f"{show} — {title}" if title and title != show else show,
                "recorded_at": airing.get("datetime"), "duration": video.get("duration"),
                "size": video.get("size")}

    def finished_recording(self, path):
        metadata = self.json(recording_path(path))
        if (metadata.get("video_details") or {}).get("state") != "finished":
            raise AnalysisError("The recording is still in progress or failed.")
        return self.describe(path, metadata)

    def playlist(self, path):
        watch = self.json(recording_path(path) + "/watch", method="POST")
        url = dvr_url(watch.get("playlist_url"), self.host)
        source = self.small_response(url).decode("utf-8")
        if "#EXT-X-STREAM-INF:" in source:
            lines = source.splitlines()
            variants = [lines[i + 1].strip() for i, line in enumerate(lines[:-1])
                        if line.startswith("#EXT-X-STREAM-INF:")]
            if not variants or not variants[0] or variants[0].startswith("#"):
                raise AnalysisError("The Tablo returned no playback variant.")
            url = dvr_url(variants[0], self.host, url)
            source = self.small_response(url).decode("utf-8")
        return media_plan(source, url, self.host)

    def download(self, url, path, size, deadline):
        with self.open(url, headers={"Range": f"bytes=0-{size - 1}"}) as response:
            content_range = response.headers.get("Content-Range", "")
            if response.status != 206 or not content_range.startswith(f"bytes 0-{size - 1}/"):
                raise AnalysisError("The Tablo did not serve the requested recording byte range.")
            with path.open("xb") as output:
                remaining = size
                while remaining:
                    if time.monotonic() >= deadline:
                        raise AnalysisError("Timed out reading the recording from the Tablo.")
                    chunk = response.read(min(1024 * 1024, remaining))
                    if not chunk:
                        raise AnalysisError("The Tablo ended the recording transfer early.")
                    output.write(chunk)
                    remaining -= len(chunk)


def run_command(args, cwd, timeout, allowed=(0,)):
    with tempfile.TemporaryFile() as output:
        proc = subprocess.run(args, cwd=cwd, stdout=output, stderr=output, timeout=timeout)
        if proc.returncode not in allowed:
            raise AnalysisError(f"{args[0]} failed with exit code {proc.returncode}.")
        output.seek(0)
        return output.read(4096).decode(errors="replace").strip()


def detector_info():
    revision = Path("/usr/local/bin/comskip.commit")
    return {"name": "Comskip", "revision": revision.read_text().strip() if revision.exists() else None,
            "config_sha256": hashlib.sha256((APP / "comskip.ini").read_bytes()).hexdigest()}


def analysis(dvr, recording, max_bytes, scratch, update_status):
    path = recording["path"]
    size = recording["size"]
    duration = recording["duration"]
    if not isinstance(size, int) or not 0 < size <= max_bytes:
        raise AnalysisError(f"The recording exceeds this prototype’s {max_bytes // (1024 ** 2)} MiB limit.")
    if not isinstance(duration, (int, float)) or not 0 < duration <= 7200:
        raise AnalysisError("Choose a finished recording no longer than two hours.")

    manifest, assets, hls_duration = dvr.playlist(path)
    if sum(size for _, size in assets.values()) > max_bytes:
        raise AnalysisError("The recorded video exceeds the analysis size limit.")
    if abs(duration - hls_duration) > 6:
        raise AnalysisError("The Tablo’s playback duration differs from its recording metadata.")

    with tempfile.TemporaryDirectory(prefix="tablo-analysis-", dir=scratch) as directory:
        work = Path(directory)
        update_status("Reading recording")
        deadline = time.monotonic() + 300
        for url, (filename, size) in assets.items():
            dvr.download(url, work / filename, size, deadline)
        (work / "source.m3u8").write_text(manifest)
        update_status("Preparing playback timeline")
        run_command(["ffmpeg", "-nostdin", "-v", "error", "-xerror",
                     "-protocol_whitelist", "file", "-i", "source.m3u8",
                     "-map", "0:v:0", "-map", "0:a:0?", "-c", "copy",
                     "-muxdelay", "0", "-muxpreload", "0", "recording.ts"], work, 240)
        runtime = float(run_command([
            "ffprobe", "-v", "error", "-show_entries", "format=duration", "-of",
            "default=noprint_wrappers=1:nokey=1", "recording.ts",
        ], work, 20))
        if not math.isfinite(runtime) or abs(runtime - hls_duration) > 6:
            raise AnalysisError("The temporary video duration does not match the HLS timeline.")

        update_status("Detecting commercial breaks")
        run_command(["comskip", f"--ini={APP / 'comskip.ini'}", "recording.ts"],
                    work, 1800, (0, 1))
        edl = work / "recording.edl"
        if not edl.is_file():
            raise AnalysisError("Comskip did not produce a reviewable timestamp file.")
        marks = parse_edl(edl.read_text(), min(hls_duration, runtime))

    return {"schema_version": 1, "recording": recording, "duration_seconds": round(hls_duration, 3),
            "timebase": "seconds_from_original_hls_playback_start", "created_at": datetime.now(timezone.utc).isoformat(),
            "detector": detector_info(),
            "candidates": marks, "review": {}}


class Jobs:
    def __init__(self, data, scratch, dvr, max_bytes):
        self.data, self.scratch, self.dvr, self.max_bytes = data, scratch, dvr, max_bytes
        self.lock = threading.Lock()
        self.running, self.latest = None, None

    def submit(self, path):
        recording = self.dvr.finished_recording(path)
        identity = json.dumps([self.dvr.host, path, recording["duration"], recording["size"],
                               recording["recorded_at"], detector_info()], separators=(",", ":"))
        job_id = hashlib.sha256(identity.encode()).hexdigest()[:24]
        with self.lock:
            if self.sidecar(job_id).exists():
                return job_id
            if self.running:
                if self.running["id"] == job_id:
                    return job_id
                raise AnalysisError("Another recording is being analyzed. Wait for it to finish.")
            job = {"id": job_id, "status": "running", "stage": "Checking recording", "recording": recording}
            self.running = job
            threading.Thread(target=self.run, args=(job, recording), daemon=True).start()
        return job_id

    def run(self, job, recording):
        try:
            def update(stage):
                with self.lock:
                    job["stage"] = stage

            result = analysis(self.dvr, recording, self.max_bytes, self.scratch, update)
            with self.lock:
                self.write(job["id"], result)
                self.latest = self.running = None
        except Exception as exc:
            with self.lock:
                # Network exceptions can contain a private DVR playback token.
                detail = str(exc) if isinstance(exc, AnalysisError) else "The recording could not be processed."
                self.latest = {**job, "status": "failed", "error": detail}
                self.running = None
            if not isinstance(exc, AnalysisError):
                print(f"Analysis failed: {type(exc).__name__}", flush=True)

    def sidecar(self, job_id):
        if not JOB_ID.fullmatch(job_id):
            raise AnalysisError("Invalid analysis ID.")
        return self.data / f"{job_id}.json"

    def get(self, job_id):
        with self.lock:
            for job in (self.running, self.latest):
                if job and job["id"] == job_id:
                    return dict(job)
            path = self.sidecar(job_id)
            if path.exists():
                return {"id": job_id, "status": "ready", **json.loads(path.read_text())}
            return None

    def list(self):
        with self.lock:
            results = [{"id": path.stem, "recording": json.loads(path.read_text())["recording"]}
                       for path in sorted(self.data.glob("*.json"), key=lambda f: f.stat().st_mtime, reverse=True)
                       if JOB_ID.fullmatch(path.stem)]
            active = [dict(job) for job in (self.running, self.latest) if job]
            return [*active, *results]

    def review(self, job_id, candidate_id, decision):
        if type(candidate_id) is not int or decision not in ("accepted", "rejected", "pending"):
            raise AnalysisError("Invalid review decision.")
        with self.lock:
            path = self.sidecar(job_id)
            if not path.is_file():
                return None
            report = json.loads(path.read_text())
            if not any(m["id"] == candidate_id for m in report["candidates"]):
                raise AnalysisError("No candidate with that ID exists.")
            if decision == "pending":
                report["review"].pop(str(candidate_id), None)
            else:
                report["review"][str(candidate_id)] = {
                    "decision": decision, "updated_at": datetime.now(timezone.utc).isoformat(),
                }
            self.write(job_id, report)
        return self.get(job_id)

    def write(self, job_id, report):
        path = self.sidecar(job_id)
        temporary = path.with_suffix(".tmp")
        temporary.write_text(json.dumps(report, indent=2) + "\n")
        temporary.replace(path)


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, payload, mime="application/json"):
        body = json.dumps(payload).encode() if mime == "application/json" else payload
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.dispatch()

    def do_POST(self):
        self.dispatch()

    def dispatch(self):
        host = self.headers.get("Host", "").partition(":")[0]
        if host not in ("localhost", "127.0.0.1"):
            self.reply(HTTPStatus.FORBIDDEN, {"error": "Use localhost to review recordings."})
            return
        path = self.path
        jobs = self.server.jobs
        try:
            if self.command == "GET":
                if path == "/":
                    self.reply(200, (APP / "review.html").read_bytes(), "text/html; charset=utf-8")
                    return
                if path == "/health":
                    self.reply(200, {"status": "ok"})
                    return
                if path == "/api/recordings":
                    self.reply(200, jobs.dvr.recordings())
                    return
                if path == "/api/jobs":
                    self.reply(200, jobs.list())
                    return
                if match := re.fullmatch(r"/api/jobs/([a-f0-9]{24})", path):
                    result = jobs.get(match[1])
                    if result is not None:
                        self.reply(200, result)
                        return
            elif self.command == "POST" and (path == "/api/jobs" or path == "/api/review"):
                body = self.read_json()
                if path == "/api/jobs":
                    self.reply(202, {"id": jobs.submit(recording_path(body.get("recording_path")))})
                    return
                if not isinstance(body.get("id"), str):
                    raise AnalysisError("Invalid analysis ID.")
                result = jobs.review(body["id"], body.get("candidate_id"), body.get("decision"))
                if result is not None:
                    self.reply(200, result)
                    return
            self.reply(404, {"error": "Not found."})
        except AnalysisError as exc:
            self.reply(400, {"error": str(exc)})
        except (OSError, ValueError):
            self.reply(502, {"error": "Couldn’t read the Tablo or complete this request."})

    def read_json(self):
        if self.headers.get_content_type() != "application/json":
            raise AnalysisError("Send a JSON request.")
        try:
            length = int(self.headers.get("Content-Length", 0))
            if not 0 < length <= 4096:
                raise AnalysisError("Invalid request size.")
            body = json.loads(self.rfile.read(length))
        except (ValueError, UnicodeError) as exc:
            raise AnalysisError("Invalid JSON request.") from exc
        if not isinstance(body, dict):
            raise AnalysisError("Send a JSON object.")
        return body


def main():
    data = Path(os.environ.get("TABLO_DATA", "/data"))
    scratch = Path(os.environ.get("TABLO_SCRATCH", "/scratch"))
    data.mkdir(parents=True, exist_ok=True)
    scratch.mkdir(parents=True, exist_ok=True)
    dvr = Tablo(os.environ["TABLO_HOST"])
    max_bytes = int(os.environ.get("TABLO_MAX_MIB", "900")) * 1024 ** 2
    with ThreadingHTTPServer(("0.0.0.0", 8080), Handler) as server:
        server.jobs = Jobs(data, scratch, dvr, max_bytes)
        server.serve_forever()


if __name__ == "__main__":
    main()

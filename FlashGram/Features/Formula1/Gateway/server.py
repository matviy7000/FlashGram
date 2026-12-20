#!/usr/bin/env python3
"""Small shared OpenF1 gateway for FlashGram. Bind privately behind an HTTPS reverse proxy."""
import collections
import datetime as dt
import hashlib
import json
import os
import re
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

UTC = dt.timezone.utc
MAX_EVENTS = 150_000
MAX_RESPONSE = 30 * 1024 * 1024
API = "https://api.openf1.org"
SESSION_PATH = re.compile(r"^/v1/f1/sessions/([1-9][0-9]{0,8})/(events|snapshot|results|analysis)$")
LIVE_ENDPOINTS = {
    "position": 3, "intervals": 5, "laps": 8, "race_control": 5, "weather": 30,
    "pit": 10, "stints": 20, "team_radio": 10, "location": 5, "car_data": 5,
    "championship_drivers": 30, "championship_teams": 30, "session_result": 45,
}


def now():
    return dt.datetime.now(UTC)


def iso(value=None):
    return (value or now()).astimezone(UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def parse(value):
    if not isinstance(value, str):
        return None
    try:
        result = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
        return result if result.tzinfo else None
    except ValueError:
        return None


class GatewayError(Exception):
    def __init__(self, status, kind, retry_after=None):
        super().__init__(kind)
        self.status, self.kind, self.retry_after = status, kind, retry_after


class OpenF1:
    """One shared upstream rate budget and OAuth token. Never log the credentials."""
    def __init__(self, username=None, password=None):
        self.username, self.password = username, password
        self.token = None
        self.expires = 0
        self.token_lock = threading.Lock()
        self.request_lock = threading.Lock()
        self.next_slot = 0

    @property
    def authorized(self):
        return bool(self.username and self.password)

    def _request(self, request):
        with self.request_lock:
            pause = self.next_slot - time.monotonic()
            if pause > 0:
                time.sleep(pause)
            self.next_slot = time.monotonic() + 0.35
        try:
            with urllib.request.urlopen(request, timeout=18) as response:
                payload = response.read(MAX_RESPONSE + 1)
                if len(payload) > MAX_RESPONSE:
                    raise GatewayError(502, "upstream_too_large")
                return json.loads(payload)
        except urllib.error.HTTPError as error:
            retry = error.headers.get("Retry-After")
            try:
                retry = min(120, int(retry)) if retry is not None else None
            except ValueError:
                retry = None
            raise GatewayError(error.code if error.code in (401, 403, 404, 429) else 502, "upstream_http", retry) from None
        except (ValueError, OSError):
            raise GatewayError(503, "upstream_unavailable") from None

    def access_token(self, refresh=False):
        if not self.authorized:
            raise GatewayError(403, "live_access_not_configured")
        with self.token_lock:
            if not refresh and self.token and self.expires > time.monotonic():
                return self.token
            body = urllib.parse.urlencode({"username": self.username, "password": self.password}).encode()
            result = self._request(urllib.request.Request(API + "/token", data=body, headers={
                "Content-Type": "application/x-www-form-urlencoded", "User-Agent": "FlashGram-F1-Gateway"
            }))
            token = result.get("access_token")
            if not isinstance(token, str):
                raise GatewayError(403, "upstream_authentication")
            self.token = token
            self.expires = time.monotonic() + max(30, int(result.get("expires_in", 3600)) - 60)
            return token

    def get(self, endpoint, params):
        if endpoint not in set(LIVE_ENDPOINTS) | {"sessions", "drivers", "starting_grid"}:
            raise GatewayError(400, "unsupported_endpoint")
        url = API + "/v1/" + endpoint + "?" + urllib.parse.urlencode(params)
        for attempt in range(2):
            token = self.access_token(refresh=attempt > 0)
            try:
                response = self._request(urllib.request.Request(url, headers={"Authorization": "Bearer " + token, "User-Agent": "FlashGram-F1-Gateway"}))
                if not isinstance(response, list):
                    raise GatewayError(502, "invalid_upstream_schema")
                return response
            except GatewayError as error:
                if error.status not in (401, 403) or attempt != 0:
                    raise


class Session:
    def __init__(self, key, upstream, fixture=None):
        self.key, self.upstream, self.fixture = key, upstream, fixture
        self.lock = threading.RLock()
        self.events = collections.deque()
        self.ids = {}
        self.sequence = 0
        self.drivers = []
        self.start = None
        self.end = None
        self.fetched = None
        self.missing = set()
        self.last_request = time.monotonic()
        self.running = False
        self.error = None
        self.cursor = {}
        self.lap_starts = {}
        self.published = None
        self.mode = "replay" if fixture else "live"
        if fixture:
            self.start, self.end = parse(fixture["start"]), parse(fixture.get("end"))
            self.drivers = fixture["drivers"]
            for event in fixture["events"]:
                self._add(event["type"], event["payload"], parse(event["eventTime"]), event.get("eventId"))
            self.fetched = now()
            self.published = time.monotonic()

    def _add(self, endpoint, row, stamp, explicit_id=None):
        if stamp is None:
            return
        # Stable identity reflects a record's immutable session/driver/time or lap/stint.
        identity = [self.key, endpoint, row.get("driver_number"), row.get("team_name"), iso(stamp)]
        if endpoint == "laps":
            identity = [self.key, endpoint, row.get("driver_number"), row.get("lap_number")]
        elif endpoint == "stints":
            identity = [self.key, endpoint, row.get("driver_number"), row.get("stint_number")]
        elif endpoint == "session_result":
            identity = [self.key, endpoint, row.get("driver_number")]
        elif endpoint == "race_control":
            identity += [row.get("category"), row.get("message")]
        event_id = explicit_id or hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()[:32]
        payload_hash = hashlib.sha256(json.dumps(row, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
        previous = self.ids.get(event_id)
        if previous and previous[0] == payload_hash:
            return
        revision = previous[1] + 1 if previous else 1
        self.sequence += 1
        event = {"eventId": event_id, "sequence": self.sequence, "eventTime": iso(stamp),
                 "receivedAt": iso(), "schemaVersion": 1, "type": endpoint, "revision": revision,
                 "payload": row}
        self.ids[event_id] = (payload_hash, revision, self.sequence)
        self.events.append(event)
        if len(self.events) > MAX_EVENTS:
            removed = self.events.popleft()
            known = self.ids.get(removed["eventId"])
            if known and known[2] == removed["sequence"]:
                self.ids.pop(removed["eventId"], None)

    def ingest(self, endpoint, rows, polled_at):
        with self.lock:
            samples = {}
            for row in rows:
                if not isinstance(row, dict):
                    continue
                if row.get("session_key") not in (None, self.key):
                    continue
                stamp = parse(row.get("date"))
                if endpoint == "laps":
                    start = parse(row.get("date_start"))
                    driver, lap = row.get("driver_number"), row.get("lap_number")
                    if start:
                        self.lap_starts[driver, lap] = start
                    duration = row.get("lap_duration")
                    if start and isinstance(duration, (float, int)) and 0 < duration < 3600:
                        stamp = start + dt.timedelta(seconds=duration)
                elif endpoint == "stints":
                    stamp = self.lap_starts.get((row.get("driver_number"), row.get("lap_start")))
                    row = dict(row)
                    row.pop("lap_end", None)
                elif endpoint == "session_result":
                    stamp = self.end if self.end and self.end <= polled_at else None
                elif endpoint in ("championship_drivers", "championship_teams"):
                    stamp = stamp or polled_at
                elif endpoint == "starting_grid":
                    stamp = self.start
                if endpoint in ("location", "car_data") and stamp:
                    # Keep one sample per driver per two seconds; the exact original timestamp remains.
                    bucket = (row.get("driver_number"), int(stamp.timestamp() / 2))
                    samples[bucket] = (row, stamp)
                    continue
                self._add(endpoint, row, stamp)
            for row, stamp in samples.values():
                self._add(endpoint, row, stamp)
            dates = [parse(row.get("date")) for row in rows if isinstance(row, dict)]
            dates = [date for date in dates if date]
            if dates:
                self.cursor[endpoint] = max(dates)
            self.fetched = polled_at
            self.missing.discard(endpoint)
            self.error = None

    def launch(self):
        with self.lock:
            self.last_request = time.monotonic()
            if self.running or self.fixture:
                return
            self.running = True
        threading.Thread(target=self._poll, daemon=True).start()

    def _poll(self):
        backoff = 1
        try:
            sessions = self.upstream.get("sessions", {"session_key": self.key})
            if not sessions:
                raise GatewayError(404, "session_not_found")
            session = sessions[0]
            with self.lock:
                self.start = parse(session.get("date_start"))
                self.end = parse(session.get("date_end"))
                if not self.start or session.get("is_cancelled"):
                    raise GatewayError(404, "session_unavailable")
                self.drivers = self.upstream.get("drivers", {"session_key": self.key})
            try:
                self.ingest("starting_grid", self.upstream.get("starting_grid", {"session_key": self.key}), now())
            except GatewayError:
                self.missing.add("starting_grid")
            due = {endpoint: 0 for endpoint in LIVE_ENDPOINTS}
            while time.monotonic() - self.last_request < 180:
                if self.end and now() > self.end + dt.timedelta(minutes=60):
                    break
                for endpoint, interval in LIVE_ENDPOINTS.items():
                    if time.monotonic() < due[endpoint]:
                        continue
                    params = {"session_key": self.key}
                    if endpoint in ("position", "intervals", "race_control", "weather", "pit", "team_radio", "location", "car_data"):
                        cursor = self.cursor.get(endpoint)
                        if endpoint in ("location", "car_data") and not cursor:
                            cursor = max(self.start, now() - dt.timedelta(seconds=30))
                        if cursor:
                            params["date>"] = iso(cursor - dt.timedelta(seconds=2))
                    if endpoint == "session_result" and (not self.end or now() < self.end):
                        due[endpoint] = time.monotonic() + interval
                        continue
                    try:
                        self.ingest(endpoint, self.upstream.get(endpoint, params), now())
                        backoff = 1
                    except GatewayError as error:
                        with self.lock:
                            self.missing.add(endpoint)
                            self.error = error.kind
                        if error.status in (401,403,429,502,503):
                            time.sleep(error.retry_after or min(60, backoff))
                            backoff = min(60, backoff * 2)
                    due[endpoint] = time.monotonic() + interval
                time.sleep(0.3)
        except GatewayError as error:
            with self.lock:
                self.error = error.kind
        finally:
            with self.lock:
                self.running = False

    def response(self, after, limit, aggregate=False, only_type=None):
        self.launch()
        with self.lock:
            if not self.start:
                raise GatewayError(503, self.error or "awaiting_session", 3)
            available = list(self.events)
            if self.fixture:
                elapsed = max(0, time.monotonic() - self.published) * float(os.getenv("F1_REPLAY_SPEED", "30"))
                available = [e for e in available if parse(e["eventTime"]) <= self.start + dt.timedelta(seconds=elapsed)]
            earliest = available[0]["sequence"] if available else self.sequence+1
            output = [e for e in available if e["sequence"] > after and (only_type is None or e["type"] == only_type)]
            if aggregate:
                # Latest revision per logical field; event log remains independently available.
                latest = {}
                for event in output:
                    payload = event["payload"]
                    latest[(event["type"], payload.get("driver_number"), payload.get("team_name"))] = event
                output = sorted(latest.values(), key=lambda event: event["sequence"])
            return {
                "schemaVersion": 1, "sessionKey": self.key, "mode": self.mode, "start": iso(self.start),
                "end": iso(self.end) if self.end else None, "drivers": self.drivers,
                "events": output[:limit], "cursor": output[min(limit,len(output))-1]["sequence"] if output else after,
                "earliestSequence": earliest, "gap": bool(after and after < earliest-1), "hasMore": len(output)>limit,
                "fetchedAt": iso(self.fetched) if self.fetched else iso(self.start),
                "missing": sorted(self.missing), "upstreamError": self.error
            }


class Gateway:
    def __init__(self, upstream, fixture=None):
        self.upstream, self.fixture = upstream, fixture
        self.lock = threading.Lock()
        self.sessions = {}
        self.discovery = {}
        self.push = None

    def list_sessions(self, year):
        if self.fixture:
            return [{"session_key": self.fixture["sessionKey"], "session_name": "Practice 2",
                     "date_start": self.fixture["start"], "date_end": self.fixture["end"],
                     "country_name": "Singapore", "year": 2023, "is_cancelled": False}] if year == 2023 else []
        if not self.upstream.authorized:
            raise GatewayError(403, "live_access_not_configured")
        with self.lock:
            cached = self.discovery.get(year)
            if cached and time.monotonic() - cached[0] < 300:
                return cached[1]
            rows = self.upstream.get("sessions", {"year": year})
            self.discovery[year] = (time.monotonic(), rows)
            return rows

    def get_session(self, key):
        with self.lock:
            if key not in self.sessions:
                if self.fixture and key != self.fixture["sessionKey"]:
                    raise GatewayError(404, "replay_session_not_found")
                if not self.fixture and not self.upstream.authorized:
                    raise GatewayError(403, "live_access_not_configured")
                for old_key, session in list(self.sessions.items()):
                    if not session.running and time.monotonic()-session.last_request>300:
                        del self.sessions[old_key]
                if len(self.sessions) >= 2:
                    raise GatewayError(429, "session_capacity", 30)
                self.sessions[key] = Session(key, self.upstream, self.fixture)
            return self.sessions[key]

    def capabilities(self):
        return {"schemaVersion": 1, "live": self.upstream.authorized and not self.fixture, "replay": bool(self.fixture),
                "replaySessionKey": self.fixture["sessionKey"] if self.fixture else None, "push": bool(self.push and self.push.enabled),
                "transport": "cursor-rest", "historical": "Jolpica/OpenF1"}


class Handler(BaseHTTPRequestHandler):
    server_version = "FlashGram-F1/1"
    requests = collections.defaultdict(collections.deque)
    rate_lock = threading.Lock()

    def log_message(self, fmt, *args):
        # Never log URLs, authorization headers, device tokens or upstream errors.
        return

    def respond(self, status, payload, retry=None):
        data = json.dumps(payload, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        if retry:
            self.send_header("Retry-After", str(retry))
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def admit(self):
        with self.rate_lock:
            t = time.monotonic()
            for key in list(self.requests):
                timestamps = self.requests[key]
                while timestamps and t-timestamps[0]>60: timestamps.popleft()
                if not timestamps: del self.requests[key]
            if len(self.requests)>5000:
                raise GatewayError(429, "client_capacity", 60)
            values = self.requests[self.client_address[0]]
            if len(values)>=90: raise GatewayError(429, "rate_limit", 10)
            values.append(t)

    def do_POST(self):
        try:
            self.admit()
            service = self.server.gateway.push
            if self.path != "/v1/f1/push/register" or not service or not service.authorized(self.headers.get("Authorization")):
                raise GatewayError(403, "push_access_not_configured")
            length = int(self.headers.get("Content-Length", "0"))
            if not 1 <= length <= 8192:
                raise GatewayError(400, "invalid_request")
            payload = json.loads(self.rfile.read(length))
            if not isinstance(payload, dict):
                raise GatewayError(400, "invalid_request")
            service.register(payload, self.server.gateway)
            self.respond(200, {"schemaVersion": 1, "registered": payload.get("enabled") is not False})
        except (ValueError, KeyError):
            self.respond(400, {"error": "invalid_request"})
        except GatewayError as error:
            self.respond(error.status, {"error": error.kind}, error.retry_after)

    def do_GET(self):
        try:
            self.admit()
            parsed = urllib.parse.urlsplit(self.path)
            if len(self.path)>2048: raise GatewayError(414,"request_too_large")
            gateway = self.server.gateway
            if parsed.path in ("/health", "/v1/f1/capabilities"):
                self.respond(200, gateway.capabilities())
                return
            discovery = re.fullmatch(r"/v1/f1/seasons/(20[0-9]{2})/sessions", parsed.path)
            if discovery:
                self.respond(200, gateway.list_sessions(int(discovery.group(1))))
                return
            match = SESSION_PATH.fullmatch(parsed.path)
            if not match: raise GatewayError(404, "unknown_route")
            key, action = int(match.group(1)), match.group(2)
            query = urllib.parse.parse_qs(parsed.query)
            after = int(query.get("after", ["0"])[0]); limit = int(query.get("limit", ["1000"])[0])
            if not 0<=after<=2**53 or not 1<=limit<=5000: raise GatewayError(400,"invalid_cursor")
            session = gateway.get_session(key)
            self.respond(200, session.response(after, limit, aggregate=action=="snapshot",
                         only_type="session_result" if action=="results" else None))
        except (ValueError, KeyError):
            self.respond(400, {"error":"invalid_request"})
        except GatewayError as error:
            self.respond(error.status, {"error":error.kind,"retryAfter":error.retry_after}, error.retry_after)


def main():
    fixture_path = os.getenv("F1_REPLAY_FILE")
    fixture = None
    if fixture_path:
        with open(fixture_path, encoding="utf-8") as file:
            fixture = json.load(file)
        if fixture.get("mode") != "replay" or not fixture.get("sessionKey") or not fixture.get("start"):
            raise SystemExit("Replay file requires explicit mode, session key and start.")
    gateway = Gateway(OpenF1(os.getenv("OPENF1_USERNAME"),os.getenv("OPENF1_PASSWORD")), fixture)
    server = ThreadingHTTPServer((os.getenv("F1_BIND","127.0.0.1"),int(os.getenv("F1_PORT","8787"))), Handler)
    server.gateway = gateway
    from push import PushScheduler
    gateway.push = PushScheduler()
    if gateway.push.enabled and not fixture:
        threading.Thread(target=gateway.push.run, args=(gateway,), daemon=True).start()
    print("FlashGram F1 gateway ready", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()

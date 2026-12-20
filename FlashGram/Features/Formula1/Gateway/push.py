"""Optional authorized APNs delivery. Install requirements-push.txt only on the gateway."""
import base64
import hmac
import json
import os
import pathlib
import re
import sqlite3
import threading
import time
import urllib.parse


def b64(value):
    return base64.urlsafe_b64encode(value).rstrip(b"=").decode()


class PushScheduler:
    def __init__(self):
        self.secret = os.getenv("F1_PUSH_REGISTRATION_SECRET")
        self.key_path = os.getenv("F1_APNS_KEY_PATH")
        self.key_id = os.getenv("F1_APNS_KEY_ID")
        self.team = os.getenv("F1_APNS_TEAM_ID")
        self.topic = os.getenv("F1_APNS_TOPIC")
        self.sandbox = os.getenv("F1_APNS_SANDBOX") == "1"
        self.enabled = bool(self.secret and self.key_path and self.key_id and self.team and self.topic)
        self.lock = threading.Lock()
        self.jwt = None
        self.jwt_time = 0
        self.database = None
        if self.enabled:
            import httpx
            from cryptography.hazmat.primitives import serialization
            self.http = httpx.Client(http2=True, timeout=15)
            self.key = serialization.load_pem_private_key(pathlib.Path(self.key_path).read_bytes(), password=None)
            path = os.getenv("F1_PUSH_DB", "flashgram-f1-push.sqlite")
            fd = os.open(path, os.O_CREAT | os.O_WRONLY, 0o600)
            os.close(fd)
            os.chmod(path, 0o600)
            self.database = sqlite3.connect(path, check_same_thread=False)
            self.database.execute("CREATE TABLE IF NOT EXISTS subscriptions (id TEXT PRIMARY KEY, token TEXT NOT NULL, session INTEGER NOT NULL, session_id TEXT NOT NULL, delay INTEGER NOT NULL, cursor INTEGER NOT NULL, created REAL NOT NULL)")
            self.database.commit()

    def authorized(self, header):
        return self.enabled and hmac.compare_digest(header or "", "Bearer " + self.secret)

    def register(self, data, gateway):
        if not self.enabled or not gateway.upstream.authorized or gateway.fixture:
            raise ValueError("push_unavailable")
        identifier, token, session_id = data.get("id"), data.get("token"), data.get("sessionID")
        session, delay = data.get("sessionKey"), data.get("delay", 0)
        if not isinstance(identifier,str) or not re.fullmatch(r"[a-fA-F0-9-]{36}",identifier):
            raise ValueError("invalid_id")
        if data.get("enabled") is False:
            with self.lock:
                self.database.execute("DELETE FROM subscriptions WHERE id=?",(identifier,))
                self.database.commit()
            return
        if not isinstance(token,str) or not re.fullmatch(r"[a-fA-F0-9]{32,256}",token):
            raise ValueError("invalid_token")
        if not isinstance(session,int) or not 0<session<10**9 or not isinstance(delay,int) or not 0<=delay<=120:
            raise ValueError("invalid_session")
        if not isinstance(session_id,str) or not re.fullmatch(r"[0-9]{4}-[0-9]{1,3}:[A-Za-z0-9]+",session_id):
            raise ValueError("invalid_session_id")
        current = gateway.get_session(session)
        with current.lock:
            cursor = current.sequence
        with self.lock:
            count = self.database.execute("SELECT COUNT(*) FROM subscriptions").fetchone()[0]
            previous = self.database.execute("SELECT session,cursor,created FROM subscriptions WHERE id=?",(identifier,)).fetchone()
            if not previous and count>=5000:
                raise ValueError("subscription_capacity")
            if previous and previous[0]==session:
                cursor, created = previous[1],previous[2]
            else:
                created=time.time()
            self.database.execute("INSERT OR REPLACE INTO subscriptions VALUES(?,?,?,?,?,?,?)",(identifier,token.lower(),session,session_id,delay,cursor,created))
            self.database.commit()

    def _jwt(self):
        if self.jwt and time.time()-self.jwt_time<45*60:
            return self.jwt
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric import ec, utils
        header=b64(json.dumps({"alg":"ES256","kid":self.key_id},separators=(",",":")).encode())
        payload=b64(json.dumps({"iss":self.team,"iat":int(time.time())},separators=(",",":")).encode())
        content=header+"."+payload
        signature=self.key.sign(content.encode(),ec.ECDSA(hashes.SHA256()))
        r,s=utils.decode_dss_signature(signature)
        self.jwt=content+"."+b64(r.to_bytes(32,"big")+s.to_bytes(32,"big"))
        self.jwt_time=time.time()
        return self.jwt

    def send(self, token, session_id):
        # Neutral by design: no race status, positions or result can leak in a push alert.
        host="api.sandbox.push.apple.com" if self.sandbox else "api.push.apple.com"
        url="https://"+host+"/3/device/"+token
        destination="flashgram://formula1/session?"+urllib.parse.urlencode({"session":session_id})
        payload={"aps":{"alert":{"title":"Formula 1","body":"Race update · FlashGram"},"sound":"default"},
                 "flashgramFormula1URL":destination}
        response=self.http.post(url,json=payload,headers={
            "authorization":"bearer "+self._jwt(),"apns-topic":self.topic,
            "apns-push-type":"alert","apns-priority":"10","apns-expiration":str(int(time.time()+300)),
        })
        return response.status_code

    def run(self,gateway):
        from server import parse
        while self.enabled:
            with self.lock:
                rows=self.database.execute("SELECT id,token,session,session_id,delay,cursor,created FROM subscriptions").fetchall()
            for identifier,token,key,session_id,delay,cursor,created in rows:
                try:
                    if time.time()-created>86_400*2:
                        with self.lock:
                            self.database.execute("DELETE FROM subscriptions WHERE id=?",(identifier,)); self.database.commit()
                        continue
                    session=gateway.get_session(key)
                    session.launch()
                    with session.lock:
                        events=[event for event in session.events if event["sequence"]>cursor]
                    new_cursor=cursor
                    due=False
                    for event in events:
                        stamp=parse(event["eventTime"])
                        if not stamp or stamp.timestamp()+delay>time.time():
                            break
                        new_cursor=event["sequence"]
                        if event["type"]=="race_control" and stamp.timestamp()>=created:
                            due=True
                    if due:
                        status=self.send(token,session_id)
                        if status==410:
                            with self.lock:
                                self.database.execute("DELETE FROM subscriptions WHERE id=?",(identifier,)); self.database.commit()
                            continue
                        if status!=200:
                            continue
                    if new_cursor!=cursor:
                        with self.lock:
                            self.database.execute("UPDATE subscriptions SET cursor=? WHERE id=?",(new_cursor,identifier))
                            self.database.commit()
                except Exception:
                    # The next bounded poll retries. Never log the token or APNs key.
                    continue
            time.sleep(8)

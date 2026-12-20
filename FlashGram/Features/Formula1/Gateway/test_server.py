import json
import threading
import unittest
import urllib.request
from pathlib import Path
from http.server import ThreadingHTTPServer
from server import Gateway, GatewayError, Handler, OpenF1, Session, parse


class GatewayTests(unittest.TestCase):
    def test_no_access(self):
        gateway=Gateway(OpenF1())
        self.assertFalse(gateway.capabilities()["live"])
        with self.assertRaises(GatewayError) as error:
            gateway.get_session(1)
        self.assertEqual(error.exception.status,403)

    def test_revision_and_cursor(self):
        session=Session(10,OpenF1())
        stamp=parse("2025-01-01T12:00:00Z")
        session.start=stamp
        session._add("position", {"driver_number":1,"position":2},stamp)
        session._add("position", {"driver_number":1,"position":2},stamp)
        session._add("position", {"driver_number":1,"position":1},stamp)
        self.assertEqual(session.sequence,2)
        self.assertEqual(session.events[-1]["revision"],2)
        self.assertEqual(session.events[0]["eventId"],session.events[1]["eventId"])

    def test_live_http_replay_contract(self):
        with (Path(__file__).parent/"replay.example.json").open() as source:
            fixture=json.load(source)
        gateway=Gateway(OpenF1(),fixture)
        server=ThreadingHTTPServer(("127.0.0.1",0),Handler)
        server.gateway=gateway
        thread=threading.Thread(target=server.serve_forever,daemon=True)
        thread.start()
        try:
            base="http://127.0.0.1:"+str(server.server_port)
            with urllib.request.urlopen(base+"/v1/f1/capabilities") as response:
                capabilities=json.load(response)
            self.assertTrue(capabilities["replay"])
            self.assertFalse(capabilities["live"])
            with urllib.request.urlopen(base+"/v1/f1/sessions/9159/events?after=0&limit=100") as response:
                data=json.load(response)
            self.assertEqual(data["mode"],"replay")
            self.assertEqual(data["schemaVersion"],1)
            self.assertEqual(data["sessionKey"],9159)
            self.assertTrue(data["events"])
            self.assertLess(len(data["events"]),len(fixture["events"]))
            with urllib.request.urlopen(base+"/v1/f1/seasons/2023/sessions") as response:
                discovery=json.load(response)
            self.assertEqual(discovery[0]["session_key"],9159)
        finally:
            server.shutdown()
            server.server_close()


if __name__=="__main__":
    unittest.main()

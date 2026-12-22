import Foundation

/// Calendar and UTC session times published by Formula 1 / FIA for 2027.
/// Used when Jolpica has not yet populated the new season. A live provider with
/// actual schedule data always takes precedence over this dated snapshot.
/// https://www.formula1.com/en/racing/2027
/// https://www.fia.com/news/2027-fia-formula-one-world-championship-calendar-announced
/// Session timestamps from each event's official structured SportsEvent data.
/// Circuit identifiers and coordinates from Jolpica's 2021, 2025 and 2026 calendars.
public enum F1PublishedCalendar {
    public static let sourceURL = "https://www.formula1.com/en/racing/2027"
    public static let publishedAt = F1Date.parse("2026-12-09T11:11:00Z")!

    public static func events(year: Int) -> [F1Event] { year == 2027 ? calendar : [] }

    private static let calendar: [F1Event] = {
        guard let rows = try? JSONDecoder().decode([F1JSON].self, from: Data(json.utf8)) else { return [] }
        return rows.compactMap { row in
            guard var event = F1Event(row) else { return nil }
            event.sessions = row["sessions"].list.compactMap { session in
                guard let raw = session["kind"].text, let kind = F1SessionKind(rawValue: raw),
                      let start = F1Date.parse(session["start"].text) else { return nil }
                return F1Session(eventID: event.id, kind: kind, start: start,
                                 end: F1Date.parse(session["end"].text), trackOffset: session["offset"].text)
            }.sorted { $0.start < $1.start }
            return event
        }
    }()

    private static let json = """
    [
      {"season": 2027, "round": 1, "raceName": "Bahrain Grand Prix", "date": "2027-03-14", "time": "15:00:00Z", "Circuit": {"circuitId": "bahrain", "url": "https://en.wikipedia.org/wiki/Bahrain_International_Circuit", "circuitName": "Bahrain International Circuit", "Location": {"lat": "26.0325", "long": "50.5106", "locality": "Sakhir", "country": "Bahrain"}}, "sessions": [
        {"kind": "practice1", "start": "2027-03-12T11:30:00Z", "end": "2027-03-12T12:30:00Z", "offset": "+03:00:00"},
        {"kind": "sprintQualifying", "start": "2027-03-12T15:30:00Z", "end": "2027-03-12T16:14:00Z", "offset": "+03:00:00"},
        {"kind": "sprint", "start": "2027-03-13T12:00:00Z", "end": "2027-03-13T13:00:00Z", "offset": "+03:00:00"},
        {"kind": "qualifying", "start": "2027-03-13T16:00:00Z", "end": "2027-03-13T17:00:00Z", "offset": "+03:00:00"},
        {"kind": "race", "start": "2027-03-14T15:00:00Z", "end": "2027-03-14T17:00:00Z", "offset": "+03:00:00"}
      ]},
      {"season": 2027, "round": 2, "raceName": "Saudi Arabian Grand Prix", "date": "2027-03-21", "time": "18:00:00Z", "Circuit": {"circuitId": "jeddah", "url": "https://en.wikipedia.org/wiki/Jeddah_Corniche_Circuit", "circuitName": "Jeddah Corniche Circuit", "Location": {"lat": "21.6319", "long": "39.1044", "locality": "Jeddah", "country": "Saudi Arabia"}}, "sessions": [
        {"kind": "practice1", "start": "2027-03-19T13:30:00Z", "end": "2027-03-19T14:30:00Z", "offset": "+03:00:00"},
        {"kind": "practice2", "start": "2027-03-19T17:00:00Z", "end": "2027-03-19T18:00:00Z", "offset": "+03:00:00"},
        {"kind": "practice3", "start": "2027-03-20T13:30:00Z", "end": "2027-03-20T14:30:00Z", "offset": "+03:00:00"},
        {"kind": "qualifying", "start": "2027-03-20T17:00:00Z", "end": "2027-03-20T18:00:00Z", "offset": "+03:00:00"},
        {"kind": "race", "start": "2027-03-21T18:00:00Z", "end": "2027-03-21T20:00:00Z", "offset": "+03:00:00"}
      ]},
      {"season": 2027, "round": 3, "raceName": "Australian Grand Prix", "date": "2027-04-04", "time": "05:00:00Z", "Circuit": {"circuitId": "albert_park", "url": "https://en.wikipedia.org/wiki/Albert_Park_Circuit", "circuitName": "Albert Park Grand Prix Circuit", "Location": {"lat": "-37.8497", "long": "144.968", "locality": "Melbourne", "country": "Australia"}}, "sessions": [
        {"kind": "practice1", "start": "2027-04-02T01:30:00Z", "end": "2027-04-02T02:30:00Z", "offset": "+11:00:00"},
        {"kind": "sprintQualifying", "start": "2027-04-02T05:30:00Z", "end": "2027-04-02T06:14:00Z", "offset": "+11:00:00"},
        {"kind": "sprint", "start": "2027-04-03T01:00:00Z", "end": "2027-04-03T02:00:00Z", "offset": "+11:00:00"},
        {"kind": "qualifying", "start": "2027-04-03T05:00:00Z", "end": "2027-04-03T06:00:00Z", "offset": "+11:00:00"},
        {"kind": "race", "start": "2027-04-04T05:00:00Z", "end": "2027-04-04T07:00:00Z", "offset": "+10:00:00"}
      ]},
      {"season": 2027, "round": 4, "raceName": "Japanese Grand Prix", "date": "2027-04-11", "time": "06:00:00Z", "Circuit": {"circuitId": "suzuka", "url": "https://en.wikipedia.org/wiki/Suzuka_International_Racing_Course", "circuitName": "Suzuka Circuit", "Location": {"lat": "34.8431", "long": "136.541", "locality": "Suzuka", "country": "Japan"}}, "sessions": [
        {"kind": "practice1", "start": "2027-04-09T02:30:00Z", "end": "2027-04-09T03:30:00Z", "offset": "+09:00:00"},
        {"kind": "sprintQualifying", "start": "2027-04-09T06:30:00Z", "end": "2027-04-09T07:14:00Z", "offset": "+09:00:00"},
        {"kind": "sprint", "start": "2027-04-10T02:00:00Z", "end": "2027-04-10T03:00:00Z", "offset": "+09:00:00"},
        {"kind": "qualifying", "start": "2027-04-10T06:00:00Z", "end": "2027-04-10T07:00:00Z", "offset": "+09:00:00"},
        {"kind": "race", "start": "2027-04-11T06:00:00Z", "end": "2027-04-11T08:00:00Z", "offset": "+09:00:00"}
      ]},
      {"season": 2027, "round": 5, "raceName": "Chinese Grand Prix", "date": "2027-04-18", "time": "07:00:00Z", "Circuit": {"circuitId": "shanghai", "url": "https://en.wikipedia.org/wiki/Shanghai_International_Circuit", "circuitName": "Shanghai International Circuit", "Location": {"lat": "31.3389", "long": "121.22", "locality": "Shanghai", "country": "China"}}, "sessions": [
        {"kind": "practice1", "start": "2027-04-16T05:30:00Z", "end": "2027-04-16T06:30:00Z", "offset": "+08:00:00"},
        {"kind": "practice2", "start": "2027-04-16T09:00:00Z", "end": "2027-04-16T10:00:00Z", "offset": "+08:00:00"},
        {"kind": "practice3", "start": "2027-04-17T04:30:00Z", "end": "2027-04-17T05:30:00Z", "offset": "+08:00:00"},
        {"kind": "qualifying", "start": "2027-04-17T08:00:00Z", "end": "2027-04-17T09:00:00Z", "offset": "+08:00:00"},
        {"kind": "race", "start": "2027-04-18T07:00:00Z", "end": "2027-04-18T09:00:00Z", "offset": "+08:00:00"}
      ]},
      {"season": 2027, "round": 6, "raceName": "Miami Grand Prix", "date": "2027-05-02", "time": "20:00:00Z", "Circuit": {"circuitId": "miami", "url": "https://en.wikipedia.org/wiki/Miami_International_Autodrome", "circuitName": "Miami International Autodrome", "Location": {"lat": "25.9581", "long": "-80.2389", "locality": "Miami", "country": "USA"}}, "sessions": [
        {"kind": "practice1", "start": "2027-04-30T17:30:00Z", "end": "2027-04-30T18:30:00Z", "offset": "-04:00:00"},
        {"kind": "practice2", "start": "2027-04-30T21:00:00Z", "end": "2027-04-30T22:00:00Z", "offset": "-04:00:00"},
        {"kind": "practice3", "start": "2027-05-01T16:30:00Z", "end": "2027-05-01T17:30:00Z", "offset": "-04:00:00"},
        {"kind": "qualifying", "start": "2027-05-01T20:00:00Z", "end": "2027-05-01T21:00:00Z", "offset": "-04:00:00"},
        {"kind": "race", "start": "2027-05-02T20:00:00Z", "end": "2027-05-02T22:00:00Z", "offset": "-04:00:00"}
      ]},
      {"season": 2027, "round": 7, "raceName": "Canadian Grand Prix", "date": "2027-05-23", "time": "19:00:00Z", "Circuit": {"circuitId": "villeneuve", "url": "https://en.wikipedia.org/wiki/Circuit_Gilles_Villeneuve", "circuitName": "Circuit Gilles Villeneuve", "Location": {"lat": "45.5", "long": "-73.5228", "locality": "Montreal", "country": "Canada"}}, "sessions": [
        {"kind": "practice1", "start": "2027-05-21T16:30:00Z", "end": "2027-05-21T17:30:00Z", "offset": "-04:00:00"},
        {"kind": "sprintQualifying", "start": "2027-05-21T20:30:00Z", "end": "2027-05-21T21:14:00Z", "offset": "-04:00:00"},
        {"kind": "sprint", "start": "2027-05-22T16:00:00Z", "end": "2027-05-22T17:00:00Z", "offset": "-04:00:00"},
        {"kind": "qualifying", "start": "2027-05-22T20:00:00Z", "end": "2027-05-22T21:00:00Z", "offset": "-04:00:00"},
        {"kind": "race", "start": "2027-05-23T19:00:00Z", "end": "2027-05-23T21:00:00Z", "offset": "-04:00:00"}
      ]},
      {"season": 2027, "round": 8, "raceName": "Monaco Grand Prix", "date": "2027-06-06", "time": "13:00:00Z", "Circuit": {"circuitId": "monaco", "url": "https://en.wikipedia.org/wiki/Circuit_de_Monaco", "circuitName": "Circuit de Monaco", "Location": {"lat": "43.7347", "long": "7.42056", "locality": "Monte Carlo", "country": "Monaco"}}, "sessions": [
        {"kind": "practice1", "start": "2027-06-04T10:30:00Z", "end": "2027-06-04T11:30:00Z", "offset": "+02:00:00"},
        {"kind": "sprintQualifying", "start": "2027-06-04T14:30:00Z", "end": "2027-06-04T15:14:00Z", "offset": "+02:00:00"},
        {"kind": "sprint", "start": "2027-06-05T10:00:00Z", "end": "2027-06-05T11:00:00Z", "offset": "+02:00:00"},
        {"kind": "qualifying", "start": "2027-06-05T14:00:00Z", "end": "2027-06-05T15:00:00Z", "offset": "+02:00:00"},
        {"kind": "race", "start": "2027-06-06T13:00:00Z", "end": "2027-06-06T15:00:00Z", "offset": "+02:00:00"}
      ]},
      {"season": 2027, "round": 9, "raceName": "Portuguese Grand Prix", "date": "2027-06-20", "time": "14:00:00Z", "Circuit": {"circuitId": "portimao", "url": "https://en.wikipedia.org/wiki/Algarve_International_Circuit", "circuitName": "Autódromo Internacional do Algarve", "Location": {"lat": "37.227", "long": "-8.6267", "locality": "Portimão", "country": "Portugal"}}, "sessions": [
        {"kind": "practice1", "start": "2027-06-18T12:30:00Z", "end": "2027-06-18T13:30:00Z", "offset": "+01:00:00"},
        {"kind": "practice2", "start": "2027-06-18T16:00:00Z", "end": "2027-06-18T17:00:00Z", "offset": "+01:00:00"},
        {"kind": "practice3", "start": "2027-06-19T11:30:00Z", "end": "2027-06-19T12:30:00Z", "offset": "+01:00:00"},
        {"kind": "qualifying", "start": "2027-06-19T15:00:00Z", "end": "2027-06-19T16:00:00Z", "offset": "+01:00:00"},
        {"kind": "race", "start": "2027-06-20T14:00:00Z", "end": "2027-06-20T16:00:00Z", "offset": "+01:00:00"}
      ]},
      {"season": 2027, "round": 10, "raceName": "British Grand Prix", "date": "2027-07-04", "time": "14:00:00Z", "Circuit": {"circuitId": "silverstone", "url": "https://en.wikipedia.org/wiki/Silverstone_Circuit", "circuitName": "Silverstone Circuit", "Location": {"lat": "52.0786", "long": "-1.01694", "locality": "Silverstone", "country": "UK"}}, "sessions": [
        {"kind": "practice1", "start": "2027-07-02T11:30:00Z", "end": "2027-07-02T12:30:00Z", "offset": "+01:00:00"},
        {"kind": "sprintQualifying", "start": "2027-07-02T15:30:00Z", "end": "2027-07-02T16:14:00Z", "offset": "+01:00:00"},
        {"kind": "sprint", "start": "2027-07-03T11:00:00Z", "end": "2027-07-03T12:00:00Z", "offset": "+01:00:00"},
        {"kind": "qualifying", "start": "2027-07-03T15:00:00Z", "end": "2027-07-03T16:00:00Z", "offset": "+01:00:00"},
        {"kind": "race", "start": "2027-07-04T14:00:00Z", "end": "2027-07-04T16:00:00Z", "offset": "+01:00:00"}
      ]},
      {"season": 2027, "round": 11, "raceName": "Austrian Grand Prix", "date": "2027-07-11", "time": "13:00:00Z", "Circuit": {"circuitId": "red_bull_ring", "url": "https://en.wikipedia.org/wiki/Red_Bull_Ring", "circuitName": "Red Bull Ring", "Location": {"lat": "47.2197", "long": "14.7647", "locality": "Spielberg", "country": "Austria"}}, "sessions": [
        {"kind": "practice1", "start": "2027-07-09T11:30:00Z", "end": "2027-07-09T12:30:00Z", "offset": "+02:00:00"},
        {"kind": "practice2", "start": "2027-07-09T15:00:00Z", "end": "2027-07-09T16:00:00Z", "offset": "+02:00:00"},
        {"kind": "practice3", "start": "2027-07-10T10:30:00Z", "end": "2027-07-10T11:30:00Z", "offset": "+02:00:00"},
        {"kind": "qualifying", "start": "2027-07-10T14:00:00Z", "end": "2027-07-10T15:00:00Z", "offset": "+02:00:00"},
        {"kind": "race", "start": "2027-07-11T13:00:00Z", "end": "2027-07-11T15:00:00Z", "offset": "+02:00:00"}
      ]},
      {"season": 2027, "round": 12, "raceName": "Belgian Grand Prix", "date": "2027-07-25", "time": "13:00:00Z", "Circuit": {"circuitId": "spa", "url": "https://en.wikipedia.org/wiki/Circuit_de_Spa-Francorchamps", "circuitName": "Circuit de Spa-Francorchamps", "Location": {"lat": "50.4372", "long": "5.97139", "locality": "Spa", "country": "Belgium"}}, "sessions": [
        {"kind": "practice1", "start": "2027-07-23T11:30:00Z", "end": "2027-07-23T12:30:00Z", "offset": "+02:00:00"},
        {"kind": "practice2", "start": "2027-07-23T15:00:00Z", "end": "2027-07-23T16:00:00Z", "offset": "+02:00:00"},
        {"kind": "practice3", "start": "2027-07-24T10:30:00Z", "end": "2027-07-24T11:30:00Z", "offset": "+02:00:00"},
        {"kind": "qualifying", "start": "2027-07-24T14:00:00Z", "end": "2027-07-24T15:00:00Z", "offset": "+02:00:00"},
        {"kind": "race", "start": "2027-07-25T13:00:00Z", "end": "2027-07-25T15:00:00Z", "offset": "+02:00:00"}
      ]},
      {"season": 2027, "round": 13, "raceName": "Hungarian Grand Prix", "date": "2027-08-01", "time": "13:00:00Z", "Circuit": {"circuitId": "hungaroring", "url": "https://en.wikipedia.org/wiki/Hungaroring", "circuitName": "Hungaroring", "Location": {"lat": "47.5789", "long": "19.2486", "locality": "Budapest", "country": "Hungary"}}, "sessions": [
        {"kind": "practice1", "start": "2027-07-30T11:30:00Z", "end": "2027-07-30T12:30:00Z", "offset": "+02:00:00"},
        {"kind": "practice2", "start": "2027-07-30T15:00:00Z", "end": "2027-07-30T16:00:00Z", "offset": "+02:00:00"},
        {"kind": "practice3", "start": "2027-07-31T10:30:00Z", "end": "2027-07-31T11:30:00Z", "offset": "+02:00:00"},
        {"kind": "qualifying", "start": "2027-07-31T14:00:00Z", "end": "2027-07-31T15:00:00Z", "offset": "+02:00:00"},
        {"kind": "race", "start": "2027-08-01T13:00:00Z", "end": "2027-08-01T15:00:00Z", "offset": "+02:00:00"}
      ]},
      {"season": 2027, "round": 14, "raceName": "Italian Grand Prix", "date": "2027-09-05", "time": "13:00:00Z", "Circuit": {"circuitId": "monza", "url": "https://en.wikipedia.org/wiki/Monza_Circuit", "circuitName": "Autodromo Nazionale di Monza", "Location": {"lat": "45.6156", "long": "9.28111", "locality": "Monza", "country": "Italy"}}, "sessions": [
        {"kind": "practice1", "start": "2027-09-03T10:30:00Z", "end": "2027-09-03T11:30:00Z", "offset": "+02:00:00"},
        {"kind": "sprintQualifying", "start": "2027-09-03T14:30:00Z", "end": "2027-09-03T15:14:00Z", "offset": "+02:00:00"},
        {"kind": "sprint", "start": "2027-09-04T10:00:00Z", "end": "2027-09-04T11:00:00Z", "offset": "+02:00:00"},
        {"kind": "qualifying", "start": "2027-09-04T14:00:00Z", "end": "2027-09-04T15:00:00Z", "offset": "+02:00:00"},
        {"kind": "race", "start": "2027-09-05T13:00:00Z", "end": "2027-09-05T15:00:00Z", "offset": "+02:00:00"}
      ]},
      {"season": 2027, "round": 15, "raceName": "Spanish Grand Prix", "date": "2027-09-12", "time": "13:00:00Z", "Circuit": {"circuitId": "madring", "url": "https://en.wikipedia.org/wiki/Madring", "circuitName": "Madring", "Location": {"lat": "40.46528", "long": "-3.61528", "locality": "Madrid", "country": "Spain"}}, "sessions": [
        {"kind": "practice1", "start": "2027-09-10T11:30:00Z", "end": "2027-09-10T12:30:00Z", "offset": "+02:00:00"},
        {"kind": "practice2", "start": "2027-09-10T15:00:00Z", "end": "2027-09-10T16:00:00Z", "offset": "+02:00:00"},
        {"kind": "practice3", "start": "2027-09-11T10:30:00Z", "end": "2027-09-11T11:30:00Z", "offset": "+02:00:00"},
        {"kind": "qualifying", "start": "2027-09-11T14:00:00Z", "end": "2027-09-11T15:00:00Z", "offset": "+02:00:00"},
        {"kind": "race", "start": "2027-09-12T13:00:00Z", "end": "2027-09-12T15:00:00Z", "offset": "+02:00:00"}
      ]},
      {"season": 2027, "round": 16, "raceName": "Azerbaijan Grand Prix", "date": "2027-09-26", "time": "11:00:00Z", "Circuit": {"circuitId": "baku", "url": "https://en.wikipedia.org/wiki/Baku_City_Circuit", "circuitName": "Baku City Circuit", "Location": {"lat": "40.3725", "long": "49.8533", "locality": "Baku", "country": "Azerbaijan"}}, "sessions": [
        {"kind": "practice1", "start": "2027-09-24T08:30:00Z", "end": "2027-09-24T09:30:00Z", "offset": "+04:00:00"},
        {"kind": "practice2", "start": "2027-09-24T12:00:00Z", "end": "2027-09-24T13:00:00Z", "offset": "+04:00:00"},
        {"kind": "practice3", "start": "2027-09-25T08:30:00Z", "end": "2027-09-25T09:30:00Z", "offset": "+04:00:00"},
        {"kind": "qualifying", "start": "2027-09-25T12:00:00Z", "end": "2027-09-25T13:00:00Z", "offset": "+04:00:00"},
        {"kind": "race", "start": "2027-09-26T11:00:00Z", "end": "2027-09-26T13:00:00Z", "offset": "+04:00:00"}
      ]},
      {"season": 2027, "round": 17, "raceName": "Turkish Grand Prix", "date": "2027-10-03", "time": "12:00:00Z", "Circuit": {"circuitId": "istanbul", "url": "https://en.wikipedia.org/wiki/Istanbul_Park", "circuitName": "Istanbul Park", "Location": {"lat": "40.9517", "long": "29.405", "locality": "Istanbul", "country": "Turkey"}}, "sessions": [
        {"kind": "practice1", "start": "2027-10-01T10:30:00Z", "end": "2027-10-01T11:30:00Z", "offset": "+03:00:00"},
        {"kind": "practice2", "start": "2027-10-01T14:00:00Z", "end": "2027-10-01T15:00:00Z", "offset": "+03:00:00"},
        {"kind": "practice3", "start": "2027-10-02T09:30:00Z", "end": "2027-10-02T10:30:00Z", "offset": "+03:00:00"},
        {"kind": "qualifying", "start": "2027-10-02T13:00:00Z", "end": "2027-10-02T14:00:00Z", "offset": "+03:00:00"},
        {"kind": "race", "start": "2027-10-03T12:00:00Z", "end": "2027-10-03T14:00:00Z", "offset": "+03:00:00"}
      ]},
      {"season": 2027, "round": 18, "raceName": "Singapore Grand Prix", "date": "2027-10-10", "time": "12:00:00Z", "Circuit": {"circuitId": "marina_bay", "url": "https://en.wikipedia.org/wiki/Marina_Bay_Street_Circuit", "circuitName": "Marina Bay Street Circuit", "Location": {"lat": "1.2914", "long": "103.864", "locality": "Marina Bay", "country": "Singapore"}}, "sessions": [
        {"kind": "practice1", "start": "2027-10-08T09:30:00Z", "end": "2027-10-08T10:30:00Z", "offset": "+08:00:00"},
        {"kind": "practice2", "start": "2027-10-08T13:00:00Z", "end": "2027-10-08T14:00:00Z", "offset": "+08:00:00"},
        {"kind": "practice3", "start": "2027-10-09T09:30:00Z", "end": "2027-10-09T10:30:00Z", "offset": "+08:00:00"},
        {"kind": "qualifying", "start": "2027-10-09T13:00:00Z", "end": "2027-10-09T14:00:00Z", "offset": "+08:00:00"},
        {"kind": "race", "start": "2027-10-10T12:00:00Z", "end": "2027-10-10T14:00:00Z", "offset": "+08:00:00"}
      ]},
      {"season": 2027, "round": 19, "raceName": "United States Grand Prix", "date": "2027-10-24", "time": "20:00:00Z", "Circuit": {"circuitId": "americas", "url": "https://en.wikipedia.org/wiki/Circuit_of_the_Americas", "circuitName": "Circuit of the Americas", "Location": {"lat": "30.1328", "long": "-97.6411", "locality": "Austin", "country": "USA"}}, "sessions": [
        {"kind": "practice1", "start": "2027-10-22T17:30:00Z", "end": "2027-10-22T18:30:00Z", "offset": "-05:00:00"},
        {"kind": "practice2", "start": "2027-10-22T21:00:00Z", "end": "2027-10-22T22:00:00Z", "offset": "-05:00:00"},
        {"kind": "practice3", "start": "2027-10-23T17:30:00Z", "end": "2027-10-23T18:30:00Z", "offset": "-05:00:00"},
        {"kind": "qualifying", "start": "2027-10-23T21:00:00Z", "end": "2027-10-23T22:00:00Z", "offset": "-05:00:00"},
        {"kind": "race", "start": "2027-10-24T20:00:00Z", "end": "2027-10-24T22:00:00Z", "offset": "-05:00:00"}
      ]},
      {"season": 2027, "round": 20, "raceName": "Mexican Grand Prix", "date": "2027-10-31", "time": "20:00:00Z", "Circuit": {"circuitId": "rodriguez", "url": "https://en.wikipedia.org/wiki/Aut%C3%B3dromo_Hermanos_Rodr%C3%ADguez", "circuitName": "Autódromo Hermanos Rodríguez", "Location": {"lat": "19.4042", "long": "-99.0907", "locality": "Mexico City", "country": "Mexico"}}, "sessions": [
        {"kind": "practice1", "start": "2027-10-29T17:30:00Z", "end": "2027-10-29T18:30:00Z", "offset": "-06:00:00"},
        {"kind": "practice2", "start": "2027-10-29T21:00:00Z", "end": "2027-10-29T21:00:00Z", "offset": "-06:00:00"},
        {"kind": "practice3", "start": "2027-10-30T17:30:00Z", "end": "2027-10-30T18:30:00Z", "offset": "-06:00:00"},
        {"kind": "qualifying", "start": "2027-10-30T21:00:00Z", "end": "2027-10-30T22:00:00Z", "offset": "-06:00:00"},
        {"kind": "race", "start": "2027-10-31T20:00:00Z", "end": "2027-10-31T22:00:00Z", "offset": "-06:00:00"}
      ]},
      {"season": 2027, "round": 21, "raceName": "São Paulo Grand Prix", "date": "2027-11-07", "time": "17:00:00Z", "Circuit": {"circuitId": "interlagos", "url": "https://en.wikipedia.org/wiki/Interlagos_Circuit", "circuitName": "Autódromo José Carlos Pace", "Location": {"lat": "-23.7036", "long": "-46.6997", "locality": "São Paulo", "country": "Brazil"}}, "sessions": [
        {"kind": "practice1", "start": "2027-11-05T14:30:00Z", "end": "2027-11-05T15:30:00Z", "offset": "-03:00:00"},
        {"kind": "sprintQualifying", "start": "2027-11-05T18:30:00Z", "end": "2027-11-05T19:14:00Z", "offset": "-03:00:00"},
        {"kind": "sprint", "start": "2027-11-06T14:00:00Z", "end": "2027-11-06T15:00:00Z", "offset": "-03:00:00"},
        {"kind": "qualifying", "start": "2027-11-06T18:00:00Z", "end": "2027-11-06T19:00:00Z", "offset": "-03:00:00"},
        {"kind": "race", "start": "2027-11-07T17:00:00Z", "end": "2027-11-07T19:00:00Z", "offset": "-03:00:00"}
      ]},
      {"season": 2027, "round": 22, "raceName": "Las Vegas Grand Prix", "date": "2027-11-21", "time": "04:00:00Z", "Circuit": {"circuitId": "vegas", "url": "https://en.wikipedia.org/wiki/Las_Vegas_Grand_Prix#Circuit", "circuitName": "Las Vegas Strip Street Circuit", "Location": {"lat": "36.1147", "long": "-115.173", "locality": "Las Vegas", "country": "USA"}}, "sessions": [
        {"kind": "practice1", "start": "2027-11-19T00:30:00Z", "end": "2027-11-19T01:30:00Z", "offset": "-08:00:00"},
        {"kind": "practice2", "start": "2027-11-19T04:00:00Z", "end": "2027-11-19T05:00:00Z", "offset": "-08:00:00"},
        {"kind": "practice3", "start": "2027-11-20T00:30:00Z", "end": "2027-11-20T01:30:00Z", "offset": "-08:00:00"},
        {"kind": "qualifying", "start": "2027-11-20T04:00:00Z", "end": "2027-11-20T05:00:00Z", "offset": "-08:00:00"},
        {"kind": "race", "start": "2027-11-21T04:00:00Z", "end": "2027-11-21T06:00:00Z", "offset": "-08:00:00"}
      ]},
      {"season": 2027, "round": 23, "raceName": "Qatar Grand Prix", "date": "2027-12-05", "time": "16:00:00Z", "Circuit": {"circuitId": "losail", "url": "https://en.wikipedia.org/wiki/Lusail_International_Circuit", "circuitName": "Lusail International Circuit", "Location": {"lat": "25.49", "long": "51.4542", "locality": "Lusail", "country": "Qatar"}}, "sessions": [
        {"kind": "practice1", "start": "2027-12-03T13:30:00Z", "end": "2027-12-03T14:30:00Z", "offset": "+03:00:00"},
        {"kind": "sprintQualifying", "start": "2027-12-03T17:30:00Z", "end": "2027-12-03T18:14:00Z", "offset": "+03:00:00"},
        {"kind": "sprint", "start": "2027-12-04T14:00:00Z", "end": "2027-12-04T15:00:00Z", "offset": "+03:00:00"},
        {"kind": "qualifying", "start": "2027-12-04T18:00:00Z", "end": "2027-12-04T19:00:00Z", "offset": "+03:00:00"},
        {"kind": "race", "start": "2027-12-05T16:00:00Z", "end": "2027-12-05T18:00:00Z", "offset": "+03:00:00"}
      ]},
      {"season": 2027, "round": 24, "raceName": "Abu Dhabi Grand Prix", "date": "2027-12-12", "time": "13:00:00Z", "Circuit": {"circuitId": "yas_marina", "url": "https://en.wikipedia.org/wiki/Yas_Marina_Circuit", "circuitName": "Yas Marina Circuit", "Location": {"lat": "24.4672", "long": "54.6031", "locality": "Abu Dhabi", "country": "UAE"}}, "sessions": [
        {"kind": "practice1", "start": "2027-12-10T09:30:00Z", "end": "2027-12-10T10:30:00Z", "offset": "+04:00:00"},
        {"kind": "sprintQualifying", "start": "2027-12-10T13:30:00Z", "end": "2027-12-10T14:14:00Z", "offset": "+04:00:00"},
        {"kind": "sprint", "start": "2027-12-11T10:00:00Z", "end": "2027-12-11T11:00:00Z", "offset": "+04:00:00"},
        {"kind": "qualifying", "start": "2027-12-11T14:00:00Z", "end": "2027-12-11T15:00:00Z", "offset": "+04:00:00"},
        {"kind": "race", "start": "2027-12-12T13:00:00Z", "end": "2027-12-12T15:00:00Z", "offset": "+04:00:00"}
      ]}
    ]
    """
}

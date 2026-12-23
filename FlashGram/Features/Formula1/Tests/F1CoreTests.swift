import Foundation
import XCTest

final class F1CoreTests: XCTestCase {
    private func json(_ raw: String) throws -> F1JSON {
        try JSONDecoder().decode(F1JSON.self, from: Data(raw.utf8))
    }

    func testJolpicaPaginationAndFractionalPoints() throws {
        let data = Data("""
        {"MRData":{"total":"2","limit":"1","offset":"0","StandingsTable":{"StandingsLists":[{"DriverStandings":[{"position":"3","points":"12.5","wins":"1","Driver":{"driverId":"driver","givenName":"Test","familyName":"Driver"},"Constructors":[{"constructorId":"team","name":"Test Team"}]}]}]}}}
        """.utf8)
        let page = try F1Page(data: data, path: ["StandingsTable","StandingsLists","DriverStandings"])
        XCTAssertEqual(page.total, 2)
        XCTAssertEqual(page.offset, 0)
        XCTAssertEqual(page.limit, 1)
        let row = try XCTUnwrap(page.records.first.flatMap(F1Standing.init))
        XCTAssertEqual(row.points, 12.5)
        XCTAssertEqual(row.teams.first?.id, "team")
        XCTAssertNil(row.driver?.number)
    }

    func testCalendarSprintAndCountryAliasMapping() throws {
        let event = try XCTUnwrap(F1Event(json("""
        {"season":"2023","round":"10","raceName":"British Grand Prix","date":"2023-07-09","time":"14:00:00Z","Circuit":{"circuitId":"silverstone","circuitName":"Silverstone","Location":{"country":"UK","locality":"Silverstone","lat":"52.0786","long":"-1.0169"}},"FirstPractice":{"date":"2023-07-07","time":"11:30:00Z"},"SprintShootout":{"date":"2023-07-08","time":"12:00:00Z"},"Sprint":{"date":"2023-07-08","time":"16:00:00Z"}}
        """)))
        XCTAssertTrue(event.isSprint)
        XCTAssertEqual(event.sessions.map(\.kind), [.practice1,.sprintShootout,.sprint,.race])
        let match = try json("""
        {"session_key":42,"session_name":"Race","country_name":"Great Britain","date_start":"2023-07-09T14:00:00Z","date_end":"2023-07-09T16:00:00Z","gmt_offset":"01:00:00"}
        """)
        let enriched = event.enriched(with: [match])
        XCTAssertEqual(enriched.race?.openF1Key, 42)
        XCTAssertEqual(enriched.race?.timezone?.secondsFromGMT(), 3600)
        XCTAssertNil(event.enriched(with: [match,match]).race?.openF1Key)
        XCTAssertEqual(F1Season(year: 2023, events: [event]).next(at: F1Date.parse("2023-07-08T12:01:00Z")!)?.session.kind, .sprint)
    }

    func testReplayRevisionsSeekAndDelay() throws {
        let start = Date(timeIntervalSince1970: 1000)
        let a = F1FeedEvent(id:"a", sequence: 1, time:start.addingTimeInterval(10), type:"position", payload:try json("{\"driver_number\":1,\"position\":2}"))
        let b = F1FeedEvent(id:"b", sequence: 2, time:start.addingTimeInterval(20), type:"pit", payload:try json("{\"driver_number\":1,\"pit_duration\":20}"))
        var timeline = F1Timeline(start:start,events:[b,a,b])
        XCTAssertNil(timeline.snapshot(at:start).drivers[1])
        XCTAssertEqual(timeline.snapshot(at:start.addingTimeInterval(30)).drivers[1]?.pitCount,1)
        XCTAssertEqual(timeline.snapshot(at:start.addingTimeInterval(30)).drivers[1]?.pitLaneDuration,20)
        let correction = F1FeedEvent(id:"a", sequence: 3, revision:2, time:a.time, type:"position", payload:try json("{\"driver_number\":1,\"position\":1}"))
        timeline.merge([correction,a])
        XCTAssertEqual(timeline.snapshot(at:start.addingTimeInterval(30)).drivers[1]?.position,1)
        XCTAssertEqual(timeline.snapshot(at:start.addingTimeInterval(15)).drivers[1]?.pitCount,0)
        XCTAssertEqual(F1Timeline.displayTime(now:start.addingTimeInterval(180),delay:120,latest:start.addingTimeInterval(150)),start.addingTimeInterval(60))
        XCTAssertEqual(F1Timeline.displayTime(now:start.addingTimeInterval(180),delay:0,latest:start.addingTimeInterval(150)),start.addingTimeInterval(150))
    }

    func testLapDoesNotLeakBeforeCompletionAndStintEndIsRemoved() throws {
        let start = F1Date.parse("2025-01-01T12:00:00Z")!
        let lap = try json("""
        {"driver_number":4,"lap_number":1,"date_start":"2025-01-01T12:00:00Z","lap_duration":90.3,"duration_sector_1":30,"duration_sector_2":30,"duration_sector_3":30.3}
        """)
        let stint = try json("""
        {"driver_number":4,"lap_start":1,"lap_end":20,"compound":"MEDIUM","tyre_age_at_start":2}
        """)
        let feed = F1Feed.archive(sessionKey:99,start:start,end:start.addingTimeInterval(200),tables:["laps":[lap],"stints":[stint]])
        XCTAssertEqual(feed.events.count,2)
        XCTAssertNil(feed.events.first(where:{$0.type=="stints"})?.payload["lap_end"].text)
        var timeline = F1Timeline(start:start,events:feed.events)
        XCTAssertNil(timeline.snapshot(at:start.addingTimeInterval(60)).drivers[4]?.lastLap)
        XCTAssertEqual(timeline.snapshot(at:start.addingTimeInterval(91)).drivers[4]?.bestLap,90.3)
        XCTAssertEqual(timeline.snapshot(at:start.addingTimeInterval(91)).drivers[4]?.tyreAge,3)
    }

    func testGapAndScoringRules() throws {
        XCTAssertEqual(F1Gap(try json("\"+1 LAP\"")),.laps(1))
        XCTAssertEqual(F1Gap(try json("1.25")),.seconds(1.25))
        XCTAssertEqual(F1PointsRules.points(year:2025,position:1),25)
        XCTAssertEqual(F1PointsRules.points(year:2021,position:2,sprint:true),2)
        XCTAssertEqual(F1PointsRules.fastestLapBonus(year:2025,position:1),0)
        XCTAssertEqual(F1PointsRules.fastestLapBonus(year:2024,position:10),1)
        XCTAssertNil(F1PointsRules.points(year:1950,position:1))
        let now=Date()
        XCTAssertNil(F1Prediction(eventID:"test",choices:["a","a","b"],now:now,start:now.addingTimeInterval(10)))
        XCTAssertNil(F1Prediction(eventID:"test",choices:["a","b","c"],now:now,start:now))
        var result = try XCTUnwrap(F1Prediction(eventID:"test",choices:["a","b","c"],now:now,start:now.addingTimeInterval(30)))
        result.grade(podium:["a","c","b"],cancelled:false)
        XCTAssertEqual(result.score,9)
        result.grade(podium:["a","b","c"],cancelled:false)
        XCTAssertEqual(result.score,15)
        result.grade(podium:["a","b","c"],cancelled:true)
        XCTAssertNil(result.score); XCTAssertTrue(result.void)
    }

    func testSpoilerAndWidgetRedaction() throws {
        let now=Date()
        let session=F1Session(eventID:"2025-1",kind:.race,start:now.addingTimeInterval(-3600),end:now)
        var preferences=F1Preferences(); preferences.spoiler = .timed; preferences.spoilerHours=1
        XCTAssertFalse(preferences.permits(session:session,now:now,live:false))
        XCTAssertTrue(preferences.permits(session:session,now:now.addingTimeInterval(3600),live:false))
        preferences.spoiler = .manual
        XCTAssertFalse(preferences.permits(session:session,now:now,live:false))
        preferences.revealedSessions.insert(session.id)
        XCTAssertTrue(preferences.permits(session:session,now:now,live:false))
        preferences.hideLive=true
        XCTAssertFalse(preferences.permits(session:session,now:now,live:true))
        let secret=F1WidgetRow(title:"WINNER",detail:"25")
        let widget=F1WidgetState(title:"Next",subtitle:"Race",date:now,sessionID:session.id,
            standings:[secret],teams:[secret],favorites:[secret],timing:[secret],result:[secret],news:[secret],staleLabel:"Cached",hiddenLabel:"Hidden",hidden:true,
            timingSessionID: session.id, timingTitle: "WINNER", resultSessionID: session.id, resultTitle: "WINNER")
        let encoded=try JSONEncoder().encode(widget)
        XCTAssertFalse(String(decoding:encoded,as:UTF8.self).contains("WINNER"))
        let redacted = try JSONDecoder().decode(F1WidgetState.self,from:encoded)
        XCTAssertEqual(redacted.schemaVersion,1)
        XCTAssertNil(redacted.timingSessionID)
        XCTAssertNil(redacted.resultSessionID)
        XCTAssertEqual(F1DeepLink(url:F1DeepLink(route:"session",sessionID:session.id).url!),F1DeepLink(route:"session",sessionID:session.id))
        XCTAssertNil(F1DeepLink(url:URL(string:"flashgram://formula1/session?session=../../")!))
    }

    func testWidgetArtworkKeepsLegacySnapshotsAndRealCircuitGeometry() throws {
        let legacy = F1WidgetState(title: "Next", subtitle: "Race", date: nil, sessionID: nil,
                                   staleLabel: "Cached", hiddenLabel: "Hidden", hidden: false)
        let decodedLegacy = try JSONDecoder().decode(F1WidgetState.self, from: JSONEncoder().encode(legacy))
        XCTAssertNil(decodedLegacy.circuitGeometryID)
        XCTAssertNil(decodedLegacy.circuitTintRGB)
        let circuit = try XCTUnwrap(F1Circuit(json("""
        {"circuitId":"bahrain","circuitName":"Bahrain International Circuit","Location":{"country":"Bahrain","locality":"Sakhir","lat":"26.0325","long":"50.5106"}}
        """)))
        let geometry = try XCTUnwrap(F1CircuitGeometry.match(circuit))
        XCTAssertEqual(geometry.id, "bh-2002")
        XCTAssertGreaterThan(geometry.points.count, 10)
        XCTAssertTrue(geometry.points.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
        let tinted = F1WidgetRow(title: "Driver", detail: "10", accentRGB: F1RacingPalette.teamRGB("ferrari"), shortTitle: "DRV")
        let widget = F1WidgetState(title: "Next", subtitle: "Race", date: nil, sessionID: nil,
                                   standings: [tinted], staleLabel: "Cached", hiddenLabel: "Hidden", hidden: false,
                                   circuitGeometryID: geometry.id, circuitTintRGB: F1RacingPalette.circuitRGB(circuit.id), daysLabel: "Days")
        let decoded = try JSONDecoder().decode(F1WidgetState.self, from: JSONEncoder().encode(widget))
        XCTAssertEqual(decoded.circuitGeometryID, geometry.id)
        XCTAssertEqual(decoded.standings.first?.accentRGB, F1RacingPalette.teamRGB("ferrari"))
        XCTAssertEqual(decoded.daysLabel, "Days")
        XCTAssertEqual(decoded.standings.first?.shortTitle, "DRV")
        XCTAssertEqual(F1DeepLink(url: F1DeepLink(route: "standings").url!)?.route, "standings")
    }

    func testPublicWidgetWorksWithCalendarAndStandingsWithoutSharedContainer() throws {
        let event = try XCTUnwrap(F1Event(json("""
        {"season":"2027","round":"1","raceName":"Bahrain Grand Prix","date":"2027-03-14","time":"15:00:00Z","Circuit":{"circuitId":"bahrain","circuitName":"Bahrain International Circuit","Location":{"country":"Bahrain","locality":"Sakhir","lat":"26.0325","long":"50.5106"}},"FirstPractice":{"date":"2027-03-12","time":"11:30:00Z"}}
        """)))
        let standing = try XCTUnwrap(F1Standing(json("""
        {"position":"1","points":"442","wins":"10","Driver":{"driverId":"antonelli","givenName":"Kimi","familyName":"Antonelli","code":"ANT"},"Constructors":[{"constructorId":"mercedes","name":"Mercedes"}]}
        """)))
        let now = try XCTUnwrap(F1Date.parse("2026-12-22T00:00:00Z"))
        let state = try XCTUnwrap(F1WidgetPublicData.snapshot(events: [event], drivers: [standing], teams: [], now: now))
        XCTAssertEqual(state.title, event.name)
        XCTAssertEqual(state.sessionID, event.sessions.first?.id)
        XCTAssertEqual(state.circuitGeometryID, "bh-2002")
        XCTAssertEqual(state.standings.first?.shortTitle, "ANT")
        XCTAssertEqual(state.standings.first?.accentRGB, F1RacingPalette.teamRGB("mercedes"))
        XCTAssertEqual(state.schedule.count, 2)
        XCTAssertTrue(state.favorites.isEmpty)
        let breakState = try XCTUnwrap(F1WidgetPublicData.snapshot(events: [], drivers: [standing], teams: [], now: now))
        XCTAssertNil(breakState.date)
        XCTAssertEqual(breakState.standings.first?.title, standing.name)
    }

    func testPublishedCalendarProvidesOfficial2027Schedule() throws {
        let events = F1PublishedCalendar.events(year: 2027)
        XCTAssertEqual(events.count, 24)
        XCTAssertEqual(events.filter(\.isSprint).count, 10)
        XCTAssertEqual(Set(events.map(\.id)).count, 24)
        XCTAssertTrue(events.allSatisfy { $0.sessions.count == 5 })
        let first = try XCTUnwrap(events.first)
        XCTAssertEqual(first.circuit.id, "bahrain")
        XCTAssertEqual(first.sessions.first?.start, F1Date.parse("2027-03-12T11:30:00Z"))
        XCTAssertEqual(first.race?.timezone?.secondsFromGMT(), 10_800)
        let vegas = try XCTUnwrap(events.first { $0.circuit.id == "vegas" })
        XCTAssertEqual(vegas.race?.start, F1Date.parse("2027-11-21T04:00:00Z"))
        XCTAssertTrue(F1PublishedCalendar.events(year: 2026).isEmpty)
    }

    func testSavedRaceSurvivesStorageAndLegacyStateStillDecodes() throws {
        let event = try XCTUnwrap(F1Event(json("""
        {"season":"2025","round":"1","raceName":"Bahrain Grand Prix","date":"2025-04-13","time":"15:00:00Z","Circuit":{"circuitId":"bahrain","circuitName":"Sakhir","Location":{"country":"Bahrain"}}}
        """)))
        let race = try XCTUnwrap(event.race)
        let legacy = try JSONEncoder().encode(F1FanState())
        var fan = try JSONDecoder().decode(F1FanState.self, from: legacy)
        XCTAssertNil(fan.savedRaces)
        fan.toggleSavedRace(event: event, session: race)
        var restored = try JSONDecoder().decode(F1FanState.self, from: JSONEncoder().encode(fan))
        XCTAssertEqual(restored.savedRaces?[race.id]?.eventName, event.name)
        restored.toggleSavedRace(event: event, session: race)
        XCTAssertTrue(restored.savedRaces?.isEmpty == true)
    }

    func testDailyQuizAndReactionIdempotency() throws {
        let day="2025-01-01"
        let questions=F1Quiz.daily(day)
        XCTAssertEqual(Set(questions.map(\.id)).count,5)
        XCTAssertEqual(Set(questions.map(\.id)).intersection(F1Quiz.daily("2025-01-02").map(\.id)),[])
        var fan=F1FanState()
        for question in questions {
            XCTAssertTrue(fan.answer(day:day,question:question,option:question.answer))
            XCTAssertFalse(fan.answer(day:day,question:question,option:question.answer))
        }
        XCTAssertEqual(fan.quizScore(day:day),5)
        fan.recordReaction(seconds:0.01)
        fan.recordReaction(seconds:0.20)
        fan.recordReaction(seconds:0.31)
        XCTAssertEqual(fan.bestReaction,0.20)
        XCTAssertEqual(fan.starts.map(\.milliseconds),[310,200])
        fan.recordFalseStart()
        XCTAssertEqual(fan.starts.map(\.milliseconds),[nil,310,200])
        XCTAssertEqual(fan.averageReaction ?? 0,0.255,accuracy:0.0001)
        XCTAssertEqual(fan.falseStarts,1)
        for _ in 0..<12 { fan.recordReaction(seconds:0.1996) }
        XCTAssertEqual(fan.starts.count,10)
        XCTAssertEqual(fan.starts.first?.grade,.frontRow)
        XCTAssertEqual([138,199,200,249,250,300,301].map(F1ReactionGrade.init(milliseconds:)),[.pole,.pole,.frontRow,.frontRow,.points,.points,.back])
        // A file from before the jump starts were kept.
        var old = F1FanState(); old.reactionResults = [0.4,0.3]
        XCTAssertEqual(try JSONDecoder().decode(F1FanState.self,from:JSONEncoder().encode(old)).starts.map(\.milliseconds),[300,400])
        XCTAssertEqual(fan.achievementProgress(now:Date()).count,20)
    }

    static var allTests = [
        ("testJolpicaPaginationAndFractionalPoints",testJolpicaPaginationAndFractionalPoints),
        ("testCalendarSprintAndCountryAliasMapping",testCalendarSprintAndCountryAliasMapping),
        ("testReplayRevisionsSeekAndDelay",testReplayRevisionsSeekAndDelay),
        ("testLapDoesNotLeakBeforeCompletionAndStintEndIsRemoved",testLapDoesNotLeakBeforeCompletionAndStintEndIsRemoved),
        ("testGapAndScoringRules",testGapAndScoringRules),
        ("testSpoilerAndWidgetRedaction",testSpoilerAndWidgetRedaction),
        ("testWidgetArtworkKeepsLegacySnapshotsAndRealCircuitGeometry",testWidgetArtworkKeepsLegacySnapshotsAndRealCircuitGeometry),
        ("testDailyQuizAndReactionIdempotency",testDailyQuizAndReactionIdempotency)
    ]

    func testCarPositionsAreSmoothAndFollowTheClock() throws {
        let positions = F1CarPositions()
        // 60 m/s to the east, with the uneven steps of the real records.
        var samples: [F1CarPositions.Sample] = [], time = 1000.0, step = 0
        while time < 1020 {
            samples.append(F1CarPositions.Sample(time: time, x: (time - 1000) * 60, y: 5, z: 2))
            time += [0.22, 0.31, 0.24, 0.35][step % 4]; step += 1
        }
        positions.add([44: samples])
        for moment in stride(from: 1003.0, to: 1017, by: 0.37) {
            let place = try XCTUnwrap(positions.place(of: 44, at: moment))
            XCTAssertEqual(place.x, (moment - 1000) * 60, accuracy: 0.05)
            XCTAssertEqual(place.y, 5, accuracy: 0.01)
            XCTAssertEqual(place.speed, 60, accuracy: 0.1)
        }
        XCTAssertNil(positions.place(of: 1, at: 1005))
        positions.setClock(time: 1005, uptime: 10, rate: 2)
        XCTAssertEqual(positions.time(at: 11.5), 1008, accuracy: 1e-9)
        positions.setClock(time: 1006, uptime: 20, rate: 0)
        XCTAssertEqual(positions.time(at: 25), 1006, accuracy: 1e-9)
        positions.removeAll()
        XCTAssertNil(positions.place(of: 44, at: 1005))
    }

    func testPositionsAreReadWithTheirTimes() throws {
        let data = Data("""
        [{"date":"2026-12-06T13:03:01.250000+00:00","session_key":1,"driver_number":4,"meeting_key":1,"x":120,"y":-340,"z":56},
         {"date":"2026-12-06T13:03:02+00:00","session_key":1,"driver_number":4,"meeting_key":1,"x":0,"y":0,"z":0},
         {"date":"2026-12-06T13:03:02.5+00:00","session_key":1,"driver_number":81,"meeting_key":1,"x":-10,"y":20,"z":3}]
        """.utf8)
        let samples = try F1CarPositions.read(data)
        let first = try XCTUnwrap(samples[4]?.first)
        XCTAssertEqual(first.time, try XCTUnwrap(F1Date.parse("2026-12-06T13:03:01Z")).timeIntervalSince1970 + 0.25, accuracy: 0.001)
        XCTAssertEqual(first.x, 12, accuracy: 1e-9)
        XCTAssertEqual(first.y, -34, accuracy: 1e-9)
        // A car that is not on the circuit has no place.
        XCTAssertEqual(samples[4]?.count, 1)
        XCTAssertEqual(samples[81]?.count, 1)
    }

    func testTrackLinesAreClosedAndMeasured() throws {
        let side = (0 ..< 40).map { index -> [Int] in
            let k = index % 10 * 1000
            return [[k, 0, 0], [10000, k, 10], [10000 - k, 10000, 20], [0, 10000 - k, 10]][index / 10]
        }
        let data = try JSONSerialization.data(withJSONObject: ["tracks": [["id": "test", "key": 1, "line": side.flatMap { $0 }, "pit": [0, 0, 0, 100, 0, 0]]]])
        let line = try XCTUnwrap(F1TrackLine.read(data)["test"])
        XCTAssertEqual(line.length, 4000, accuracy: 2)
        XCTAssertEqual(line.path(step: 50).count, 80, accuracy: 1)
        XCTAssertTrue(F1TrackLine.read(Data("{}".utf8)).isEmpty)
    }

    func testGarageKnowsEveryTeam() {
        XCTAssertEqual(F1TeamCar.all.count, 11)
        XCTAssertEqual(F1TeamCar.car("racing_bulls")?.id, "rb")
        XCTAssertEqual(F1TeamCar.car("sauber")?.id, "audi")
        XCTAssertNil(F1TeamCar.car(nil))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(Set((0 ..< 11).map { F1TeamCar.ofTheDay(start.addingTimeInterval(Double($0) * 86_400)).id }).count, 11)
    }

    func testWidgetKnowsTheRaceAndTheTeams() throws {
        let event = try XCTUnwrap(F1Event(json("""
        {"season":"2027","round":"1","raceName":"Bahrain Grand Prix","date":"2027-03-14","time":"15:00:00Z","Circuit":{"circuitId":"bahrain","circuitName":"Bahrain International Circuit","Location":{"country":"Bahrain","locality":"Sakhir","lat":"26.0325","long":"50.5106"}},"FirstPractice":{"date":"2027-03-12","time":"11:30:00Z"}}
        """)))
        let standing = try XCTUnwrap(F1Standing(json("""
        {"position":"1","points":"442","wins":"10","Driver":{"driverId":"antonelli","givenName":"Andrea Kimi","familyName":"Antonelli","code":"ANT"},"Constructors":[{"constructorId":"mercedes","name":"Mercedes"}]}
        """)))
        let now = try XCTUnwrap(F1Date.parse("2026-12-23T00:00:00Z"))
        let state = try XCTUnwrap(F1WidgetPublicData.snapshot(events: [event], drivers: [standing], teams: [], now: now)).with(favoriteTeamID: "ferrari")
        let decoded = try JSONDecoder().decode(F1WidgetState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.raceDate, event.race?.start)
        XCTAssertNotEqual(decoded.raceDate, decoded.date)
        XCTAssertEqual(decoded.favoriteTeamID, "ferrari")
        XCTAssertEqual(decoded.standings.first?.teamID, "mercedes")
        XCTAssertEqual(decoded.standings.first?.familyName, "Antonelli")
    }
}

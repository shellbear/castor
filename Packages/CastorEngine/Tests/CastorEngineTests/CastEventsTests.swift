import Foundation
import Testing
@testable import CastorEngine

@Suite struct CastEventsTests {
    private func events(_ namespace: String, _ json: String, session: Int? = 7) -> [CastClient.Event] {
        CastClient.events(
            namespace: namespace,
            payload: Data(json.utf8),
            transportId: "transport-1",
            mediaSessionId: session
        )
    }

    @Test func playingStatusBecomesSnapshot() {
        let json = #"{"type":"MEDIA_STATUS","status":[{"mediaSessionId":7,"playerState":"PLAYING","currentTime":12.5,"media":{"duration":90}}]}"#
        #expect(events(CastNamespace.media, json) == [
            .playback(.init(state: .playing, position: 12.5, duration: 90)),
        ])
    }

    @Test func finishedVideoCarriesItsIdleReason() {
        let json = #"{"type":"MEDIA_STATUS","status":[{"mediaSessionId":7,"playerState":"IDLE","idleReason":"FINISHED","currentTime":0}]}"#
        #expect(events(CastNamespace.media, json) == [
            .playback(.init(state: .idle, position: 0, idleReason: .finished)),
        ])
    }

    @Test func statusOfAnotherMediaSessionIsIgnored() {
        // The session we replaced reports INTERRUPTED; that must not end ours.
        let json = #"{"type":"MEDIA_STATUS","status":[{"mediaSessionId":6,"playerState":"IDLE","idleReason":"INTERRUPTED"}]}"#
        #expect(events(CastNamespace.media, json).isEmpty)
    }

    @Test func emptyMediaStatusYieldsNothing() {
        #expect(events(CastNamespace.media, #"{"type":"MEDIA_STATUS","status":[]}"#).isEmpty)
    }

    @Test func receiverStatusReportsVolume() {
        let json = #"{"type":"RECEIVER_STATUS","status":{"applications":[{"appId":"CC1AD845","transportId":"transport-1"}],"volume":{"level":0.4,"muted":false}}}"#
        #expect(events(CastNamespace.receiver, json) == [.volume(level: 0.4, muted: false)])
    }

    @Test func receiverWithoutOurAppMeansItStopped() {
        // Another app (or the home screen) took over the TV.
        let other = #"{"type":"RECEIVER_STATUS","status":{"applications":[{"appId":"YouTube","transportId":"transport-9"}],"volume":{"level":1,"muted":true}}}"#
        #expect(events(CastNamespace.receiver, other) == [.volume(level: 1, muted: true), .receiverStopped])

        let homeScreen = #"{"type":"RECEIVER_STATUS","status":{"volume":{"level":1,"muted":false}}}"#
        #expect(events(CastNamespace.receiver, homeScreen).contains(.receiverStopped))
    }

    @Test func otherNamespacesAndGarbageAreIgnored() {
        #expect(events("urn:x-cast:com.example", #"{"type":"WHATEVER"}"#).isEmpty)
        #expect(events(CastNamespace.media, "not json").isEmpty)
        #expect(events(CastNamespace.receiver, "not json").isEmpty)
    }
}

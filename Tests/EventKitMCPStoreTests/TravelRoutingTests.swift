import EventKitMCPCore
@testable import EventKitMCPStore
import Testing

// The routing texts Apple Calendar keeps on a travel start location. No EventKitStore here.

@Suite struct TravelRoutingTests {
    @Test func modesRoundTripThroughCalendarsRoutingTexts() {
        for mode in TravelMode.allCases {
            #expect(TravelTime.mode(routing: TravelTime.routing(mode)) == mode)
        }
        #expect(TravelTime.routing(.bicycle) == "BICYCLE")
        #expect(TravelTime.mode(routing: "Car") == nil)
        #expect(TravelTime.mode(routing: nil) == nil)
    }
}

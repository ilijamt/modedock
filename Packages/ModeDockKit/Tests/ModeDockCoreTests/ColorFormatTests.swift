import Testing

@testable import ModeDockCore

struct ColorFormatTests {
    @Test func formatsEachWay() {
        #expect(ColorFormat.hex.text(red: 1, green: 0.5, blue: 0) == "#FF8000")
        #expect(ColorFormat.rgb.text(red: 1, green: 0.5, blue: 0) == "rgb(255, 128, 0)")
        #expect(ColorFormat.hsl.text(red: 1, green: 0.5, blue: 0) == "hsl(30, 100%, 50%)")
    }

    @Test func greysHaveNoHueOrSaturation() {
        #expect(ColorFormat.hsl.text(red: 0.5, green: 0.5, blue: 0.5) == "hsl(0, 0%, 50%)")
        #expect(ColorFormat.hex.text(red: 1.2, green: -0.1, blue: 1) == "#FF00FF")
    }

    @Test func blueHue() {
        #expect(ColorFormat.hsl.text(red: 0, green: 0, blue: 1) == "hsl(240, 100%, 50%)")
    }
}

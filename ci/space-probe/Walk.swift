import XCTest

final class SpaceWalk: XCTestCase {
    struct Step: Decodable { let ids, texts: [String]; let index: Int }
    struct Route: Decodable { let key, mode, start, prefix: String; let steps: [Step] }

    @MainActor
    func testWalk() throws {
        continueAfterFailure = true
        let url = try XCTUnwrap(Bundle(for: SpaceWalk.self).url(forResource:"matrix", withExtension:"json"))
        let routes = try JSONDecoder().decode([Route].self, from: Data(contentsOf:url))
        let app = XCUIApplication()
        for route in routes {
            let name = route.key + "-" + route.mode
            app.launchEnvironment = ["PROBE_EPISODE":route.key, "PROBE_MODE":route.mode, "PROBE_START":route.start, "PROBE_RUN":name]
            if route.start.isEmpty { app.launchEnvironment.removeValue(forKey:"PROBE_START") }
            app.launchArguments = ["-AppleLanguages","(en)","-AppleLocale","en_US"]
            app.launch()
            let ok = walk(app, route, name)
            print("SPACE_CHECK \(name) \(ok ? "PASS" : "FAIL")")
            if !ok { print(String(app.debugDescription.prefix(4500))) }
            app.terminate()
        }
        XCTAssertEqual(Set(routes.map(\.key)).count, 21)
    }

    @MainActor
    func photo(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @MainActor
    func walk(_ app: XCUIApplication, _ route: Route, _ name: String) -> Bool {
        for (level, step) in route.steps.enumerated() {
            let mark = "\(name)-q\(level+1)"
            for i in 0...step.index {
                let q = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label CONTAINS %@", step.ids[i], step.texts[i])).firstMatch
                let until = Date().addingTimeInterval(i == 0 ? 20 : 5)
                while Date() < until {
                    if q.exists && q.isEnabled && q.isHittable { break }
                    Thread.sleep(forTimeInterval: 0.18)
                }
                guard q.exists && q.isEnabled && q.isHittable else {
                    photo(mark+"-missing-\(i)")
                    XCTFail("\(mark) unavailable \(step.ids[i])")
                    return false
                }
                if i < step.index {
                    let p = q.coordinate(withNormalizedOffset: CGVector(dx:0.93,dy:0.5))
                    p.press(forDuration:0.1, thenDragTo:q.coordinate(withNormalizedOffset:CGVector(dx:0.07,dy:0.5)), withVelocity: .slow, thenHoldForDuration: 0.1)
                } else {
                    photo(mark)
                    print("SPACE_TAP " + mark + " " + step.ids[i])
                    if route.mode == "edge" {
                        q.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.5)).tap()
                    } else {
                        q.tap()
                    }
                }
            }
        }
        let end = app.staticTexts.matching(NSPredicate(format: "label == %@ OR identifier == %@", "End of episode", route.prefix+".episodeEnded")).firstMatch
        let done = end.waitForExistence(timeout:20)
        if done { Thread.sleep(forTimeInterval: 1.2) }
        photo(name+"-end")
        if !done { XCTFail(name+" missing end") }
        return done
    }
}

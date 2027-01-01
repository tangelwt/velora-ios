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
        XCTAssertEqual(routes.count, 3)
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
        let step = route.steps[0]
        let opt = app.buttons.matching(NSPredicate(format:"identifier == %@ OR label CONTAINS %@", step.ids[0], step.texts[0])).firstMatch
        guard opt.waitForExistence(timeout:20) else { XCTFail("no option"); return false }
        Thread.sleep(forTimeInterval: 4)
        guard opt.isHittable, opt.isEnabled else { XCTFail("not ready"); return false }
        for (i, x) in [0.84, 0.50, 0.19].enumerated() {
            photo(name+"-before-"+String(i))
            opt.coordinate(withNormalizedOffset:CGVector(dx: CGFloat(x),dy:0.50)).tap()
            Thread.sleep(forTimeInterval: 4)
            photo(name+"-after-"+String(i))
            let same = opt.exists && opt.isEnabled && opt.isHittable
            print("SPACE_TAP \(name) x=\(x) same=\(same)")
            if !same {
                if route.steps.count > 1 {
                    let next = route.steps[1]
                    return app.buttons.matching(NSPredicate(format:"identifier == %@ OR label CONTAINS %@", next.ids[0], next.texts[0])).firstMatch.waitForExistence(timeout:8)
                }
                return app.staticTexts["End of episode"].waitForExistence(timeout:8)
            }
        }
        XCTFail("All three points failed")
        return false
    }
}

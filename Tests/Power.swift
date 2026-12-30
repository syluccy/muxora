import Foundation

@main
struct PowerTests {
    @MainActor static func main() {
        precondition(ReleaseEndpoints.latestAPI.absoluteString == "https://api.github.com/repos/syluccy/muxora/releases/latest")
        precondition(ReleaseEndpoints.latestRelease.absoluteString == "https://github.com/syluccy/muxora/releases/latest")

        var acquired = 0, released = 0, requests = 0, notifications = 0
        var delays: [Int] = []
        let power = QueuePower(acquire: {
            acquired += 1
            precondition(acquired == released + 1)
            return { released += 1 }
        }, authorize: { requests += 1 })
        var settings = Settings()
        func finish(_ cancelled: Bool, _ safe: Bool) {
            power.finish(settings, cancelled: cancelled, safeToSleep: safe,
                         notify: { notifications += 1 }, schedule: { delays.append($0) })
            precondition(acquired == released)
        }
        power.update(settings)
        power.update(settings)
        precondition(acquired == 1 && requests == 1)
        settings.awake = false
        settings.notify = false
        power.update(settings)
        precondition(released == 1)
        settings.awake = true
        settings.sleepAfter = true
        settings.sleepDelay = 37
        power.update(settings)
        precondition(acquired == 2)
        finish(false, true)
        precondition(notifications == 0 && delays == [37])
        power.update(settings)
        settings.notify = true
        power.update(settings)
        precondition(requests == 2)
        power.stop()
        finish(true, true)
        precondition(notifications == 0 && delays == [37])
        power.update(settings)
        finish(false, false)
        precondition(notifications == 1 && delays == [37])
        power.update(settings)
        settings.sleepAfter = false
        power.update(settings)
        finish(false, true)
        precondition(notifications == 2 && delays == [37])
        print("Power tests passed")
    }
}

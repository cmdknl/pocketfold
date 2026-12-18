import Foundation
import Testing
@testable import PocketFold

/// "It doesn't connect" (docs/design.md section 17): what URLSession or the answer reports, mapped
/// to the part of the way that failed, by one function.
struct ConnectTroubleTests {
    private func trouble(_ code: URLError.Code) -> ConnectTrouble? {
        ConnectTrouble.diagnose(PocketError.from(URLError(code)))
    }

    @Test func urlErrorsKeepTheirCode() {
        #expect(PocketError.from(URLError(.cannotFindHost)) == .unreachable(.cannotFindHost))
        #expect(PocketError.from(URLError(.timedOut)) == .unreachable(.timedOut))
        #expect(PocketError.from(PocketError.forbidden) == .forbidden)
        #expect(PocketError.from(CocoaError(.fileReadUnknown)) == .badResponse)
    }

    @Test func eachURLSessionErrorGoesToItsCase() {
        #expect(trouble(.cannotFindHost) == .notFound)  // -1003
        #expect(trouble(.dnsLookupFailed) == .notFound)  // -1006
        #expect(trouble(.timedOut) == .noAnswer)  // -1001
        #expect(trouble(.cannotConnectToHost) == .refused)  // -1004
        for code: URLError.Code in [.secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                                    .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                                    .clientCertificateRejected, .clientCertificateRequired] {
            #expect(trouble(code) == .insecure, "\(code.rawValue)")
        }
    }

    @Test func otherErrorsKeepTodaysText() {
        for code: URLError.Code in [.notConnectedToInternet, .networkConnectionLost, .cancelled, .badURL, .unknown] {
            #expect(trouble(code) == nil, "\(code.rawValue)")
        }
        #expect(ConnectTrouble.diagnose(.unreachable(nil)) == nil)  // the stream dropped
        #expect(ConnectTrouble.diagnose(.wrongHost) == nil)
    }

    @Test func answersAreToldApartByWhoSentThem() {
        // `tailscale serve` with nothing behind it: 502 without the backend's JSON body.
        #expect(ConnectTrouble.diagnose(.server(status: 502, code: "http_502")) == .backendDown)
        // The backend's own 502 means herdr didn't answer: not this case.
        #expect(ConnectTrouble.diagnose(.server(status: 502, code: "upstream")) == nil)
        #expect(ConnectTrouble.diagnose(.server(status: 503, code: "stats_not_ready")) == nil)
        #expect(ConnectTrouble.diagnose(.forbidden) == .forbidden)
        // Not the backend: a body it can't read, or an error without the backend's code.
        #expect(ConnectTrouble.diagnose(.badResponse) == .somethingElse)
        #expect(ConnectTrouble.diagnose(.server(status: 404, code: "http_404")) == .somethingElse)
        #expect(ConnectTrouble.diagnose(.server(status: 500, code: "http_500")) == .somethingElse)
    }

    @Test func theCrossStandsBeforeThePartThatFails() {
        #expect(ConnectTrouble.notFound.stopsBefore == .tailscale)
        for t: ConnectTrouble in [.noAnswer, .refused, .insecure] { #expect(t.stopsBefore == .computer) }
        for t: ConnectTrouble in [.backendDown, .forbidden, .somethingElse] { #expect(t.stopsBefore == .backend) }
    }

    @Test func titlesAndChecksAreTheTable() {
        #expect(ConnectTrouble.notFound.title("mybox") == "This phone can't find mybox.")
        #expect(ConnectTrouble.noAnswer.title("mybox") == "mybox doesn't answer.")
        #expect(ConnectTrouble.refused.title("mybox") == "mybox is there, but setup isn't finished.")
        #expect(ConnectTrouble.insecure.title("mybox") == "mybox can't make a secure connection yet.")
        #expect(ConnectTrouble.backendDown.title("mybox") == "Tailscale works, but the backend isn't running.")
        #expect(ConnectTrouble.forbidden.title("mybox") == "mybox doesn't allow this Tailscale login.")
        #expect(ConnectTrouble.somethingElse.title("mybox") == "Something else answers at this address.")

        let host = "mybox.tail1234.ts.net"
        let notFound = ConnectTrouble.notFound.checks(host: host)
        #expect(notFound.map(\.text) == ["Is Tailscale on, on this phone?",
                                         "Is it signed in with the same account as the computer?",
                                         "Is the host right?"])
        #expect(notFound[0].link == .tailscale && notFound[2].mono == host)
        #expect(ConnectTrouble.refused.checks(host: host)
                == [.init(text: "On a Mac, open Pocket and finish its setup. In a terminal:", mono: "pocketfold setup")])
        #expect(ConnectTrouble.backendDown.checks(host: host)[0].mono == "pocketfold status")
        #expect(ConnectTrouble.forbidden.checks(host: host)[0].mono == "pocketfold setup")
        let somethingElse = ConnectTrouble.somethingElse.checks(host: host)
        #expect(somethingElse.map(\.mono) == [host, "pocketfold update"])
        // Every line with a command says what a Mac with Pocket for Mac does first.
        for t in ConnectTrouble.allCases {
            for check in t.checks(host: host) where check.mono?.hasPrefix("pocketfold") == true {
                #expect(check.text.contains("On a Mac") && check.text.hasSuffix("In a terminal:"))
            }
        }
    }

    @Test func theInstallLineNamesTheCommandOnce() {
        #expect(PocketInstall.command == "pocketfold")
        #expect(PocketInstall.line.hasPrefix("curl -fsSL https://") && PocketInstall.line.hasSuffix("/install.sh | sh"))
        #expect(PocketInstall.macDownload.hasPrefix("https://"))
    }
}

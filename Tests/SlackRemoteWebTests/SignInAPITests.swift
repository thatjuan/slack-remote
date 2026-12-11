import Foundation
@testable import SlackRemoteWeb
import Testing

struct SignInAPITests {
    /// `auth.test` names the workspace in `team` and identifies it in `team_id`; import verification compares the ID.
    @Test func identityKeepsTeamNameAndIDApart() throws {
        let body = #"{"ok":true,"url":"https://gifmonger.slack.com/","team":"GIF Monger","user":"juan","team_id":"T02R8SSJGCU","user_id":"U05V0U3LA7L"}"#
        let identity = try JSONDecoder().decode(SignInAPI.Identity.self, from: Data(body.utf8))
        #expect(identity.team == "GIF Monger")
        #expect(identity.teamID == "T02R8SSJGCU")
        #expect(identity.user?.rawValue == "U05V0U3LA7L")
    }
}

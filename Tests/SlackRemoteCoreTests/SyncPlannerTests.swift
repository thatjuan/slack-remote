import Foundation
import SlackRemoteCore
import Testing

struct SyncPlannerTests {
    private let workspace = TeamID("T0123ABCD")!
    private let extraWorkspace = TeamID("T9999ZZZZ")!
    private let user = UserID("U0123ABCD")!
    private let otherUser = UserID("U9999ZZZZ")!
    private let earlier = Date(timeIntervalSince1970: 1_700_000_000)
    private let later = Date(timeIntervalSince1970: 1_700_000_100)

    @Test func importsRemoteAccountWithNoLocalOverlap() {
        let item = remote(id("0A"), signedIn: earlier, updated: later)
        let actions = SyncPlanner.plan(local: [], state: SyncState(), remote: [item], localCookieDigests: [:], now: later)
        #expect(actions == [.importNew(item)])
    }

    @Test func thirdMacImportsOnlyTheWinningDuplicate() {
        let older = remote(id("0A"), signedIn: earlier, updated: later)
        let newer = remote(id("0B"), signedIn: later, updated: later)
        let actions = SyncPlanner.plan(local: [], state: SyncState(), remote: [newer, older],
                                       localCookieDigests: [:], now: later)
        #expect(actions == [.importNew(newer)])

        let low = remote(id("0A"), signedIn: earlier, updated: later)
        let high = remote(id("0B"), signedIn: earlier, updated: later)
        let tie = SyncPlanner.plan(local: [], state: SyncState(), remote: [low, high],
                                   localCookieDigests: [:], now: later)
        #expect(tie == [.importNew(high)])
    }

    @Test func updatesWhenRemoteItemIsNewerAndDigestMatches() {
        let id = id("0A")
        let item = remote(id, signedIn: earlier, updated: later)
        var state = SyncState()
        state.accounts[id] = .init(itemUpdatedAt: earlier, cookieDigest: "same")
        let actions = SyncPlanner.plan(local: [local(id, signedIn: earlier)], state: state, remote: [item],
                                       localCookieDigests: [id: "same"], now: later)
        #expect(actions == [.updateCookies(item)])
    }

    @Test func exportsWhenLocalDigestChanges() {
        let id = id("0A")
        let item = remote(id, signedIn: earlier, updated: earlier)
        var state = SyncState()
        state.accounts[id] = .init(itemUpdatedAt: earlier, cookieDigest: "old")
        let actions = SyncPlanner.plan(local: [local(id, signedIn: earlier)], state: state, remote: [item],
                                       localCookieDigests: [id: "new"], now: later)
        #expect(actions == [.export(id)])
    }

    @Test func newerSignInWinsWhenBothSidesChanged() {
        let id = id("0A")
        let remoteItem = remote(id, signedIn: earlier, updated: later)
        var state = SyncState()
        state.accounts[id] = .init(itemUpdatedAt: earlier, cookieDigest: "old")
        let localWins = SyncPlanner.plan(local: [local(id, signedIn: later)], state: state, remote: [remoteItem],
                                         localCookieDigests: [id: "new"], now: later)
        #expect(localWins == [.export(id)])

        let remoteWins = SyncPlanner.plan(local: [local(id, signedIn: earlier)], state: state,
                                          remote: [remote(id, signedIn: later, updated: later)],
                                          localCookieDigests: [id: "new"], now: later)
        #expect(remoteWins == [.updateCookies(remote(id, signedIn: later, updated: later))])
    }

    @Test func tieOnSignInLetsTheRemoteCopyWin() {
        let id = id("0A")
        let item = remote(id, signedIn: earlier, updated: later)
        var state = SyncState()
        state.accounts[id] = .init(itemUpdatedAt: earlier, cookieDigest: "old")
        let actions = SyncPlanner.plan(local: [local(id, signedIn: earlier)], state: state, remote: [item],
                                       localCookieDigests: [id: "new"], now: later)
        #expect(actions == [.updateCookies(item)])
    }

    @Test func tombstoneRemovesAnOlderLocalSignInAndExportOverwritesANewerOne() {
        let id = id("0A")
        let removed = remote(id, signedIn: earlier, updated: later, removedAt: later)
        let older = SyncPlanner.plan(local: [local(id, signedIn: earlier)], state: SyncState(), remote: [removed],
                                    localCookieDigests: [:], now: later)
        #expect(older == [.removeLocal(id)])

        let newer = SyncPlanner.plan(local: [local(id, signedIn: later)], state: SyncState(),
                                    remote: [remote(id, signedIn: earlier, updated: earlier, removedAt: earlier)],
                                    localCookieDigests: [:], now: later)
        #expect(newer == [.export(id)])
    }

    @Test func tombstoneWithASuccessorImportsItBeforeRemovingTheLocalCopy() {
        let loser = id("0A")
        let winner = remote(id("0B"), signedIn: later, updated: later)
        let tombstone = remote(loser, signedIn: earlier, updated: later, removedAt: later)
        let actions = SyncPlanner.plan(local: [local(loser, signedIn: earlier)], state: SyncState(),
                                       remote: [tombstone, winner], localCookieDigests: [:], now: later)
        #expect(actions == [.replaceLocal(loser: loser, winner: winner)])
    }

    @Test func prunesTombstonesOlderThanThirtyDays() {
        let id = id("0A")
        let removedAt = earlier
        let fresh = removedAt.addingTimeInterval(SyncPlanner.tombstoneLifetime)
        let expired = removedAt.addingTimeInterval(SyncPlanner.tombstoneLifetime + 1)
        let item = remote(id, signedIn: earlier, updated: removedAt, removedAt: removedAt)

        let kept = SyncPlanner.plan(local: [], state: SyncState(), remote: [item], localCookieDigests: [:], now: fresh)
        #expect(kept == [])

        let pruned = SyncPlanner.plan(local: [], state: SyncState(), remote: [item], localCookieDigests: [:], now: expired)
        #expect(pruned == [.prune(id)])

        let removedAndPruned = SyncPlanner.plan(local: [local(id, signedIn: earlier.addingTimeInterval(-1))],
                                                state: SyncState(), remote: [item], localCookieDigests: [:], now: expired)
        #expect(removedAndPruned == [.removeLocal(id), .prune(id)])
    }

    @Test func missingKeychainItemExportsAndNeverRemoves() {
        let id = id("0A")
        let actions = SyncPlanner.plan(local: [local(id, signedIn: earlier)], state: SyncState(), remote: [],
                                      localCookieDigests: [id: "local"], now: later)
        #expect(actions == [.export(id)])
        #expect(!actions.contains(.removeLocal(id)))
    }

    @Test func firstRunDuplicateKeepsTheNewerSignIn() {
        let olderID = id("0A")
        let newerID = id("0B")
        let actions = SyncPlanner.plan(local: [local(olderID, signedIn: earlier)], state: SyncState(),
                                      remote: [remote(newerID, signedIn: later, updated: later)],
                                      localCookieDigests: [:], now: later)
        #expect(actions == [.replaceLocal(loser: olderID, winner: remote(newerID, signedIn: later, updated: later))])

        let localWins = SyncPlanner.plan(local: [local(newerID, signedIn: later)], state: SyncState(),
                                        remote: [remote(olderID, signedIn: earlier, updated: earlier)],
                                        localCookieDigests: [:], now: later)
        #expect(localWins == [.export(newerID), .tombstone(olderID)])
    }

    @Test func firstRunTieUsesTheLargerUUIDString() {
        let smaller = id("0A")
        let larger = id("0B")
        #expect(larger.rawValue.uuidString > smaller.rawValue.uuidString)
        let remoteWins = SyncPlanner.plan(local: [local(smaller, signedIn: earlier)], state: SyncState(),
                                         remote: [remote(larger, signedIn: earlier, updated: later)],
                                         localCookieDigests: [:], now: later)
        #expect(remoteWins == [.replaceLocal(loser: smaller, winner: remote(larger, signedIn: earlier, updated: later))])

        let localWins = SyncPlanner.plan(local: [local(larger, signedIn: earlier)], state: SyncState(),
                                        remote: [remote(smaller, signedIn: earlier, updated: later)],
                                        localCookieDigests: [:], now: later)
        #expect(localWins == [.export(larger), .tombstone(smaller)])
    }

    @Test func differentUsersAndExtraWorkspacesChangeNothing() {
        let localID = id("0A")
        let remoteID = id("0B")
        let users = SyncPlanner.plan(
            local: [local(localID, signedIn: later, user: user)],
            state: SyncState(),
            remote: [remote(remoteID, signedIn: earlier, updated: later, user: otherUser)],
            localCookieDigests: [:], now: later)
        #expect(users == [.conflict(team: workspace, reason: "different_user")])

        let record = local(localID, signedIn: later, teams: [team(workspace), team(extraWorkspace, name: "Other")])
        let extra = SyncPlanner.plan(local: [record], state: SyncState(),
                                    remote: [remote(remoteID, signedIn: later, updated: later)],
                                    localCookieDigests: [:], now: later)
        #expect(extra == [.conflict(team: extraWorkspace, reason: "extra_workspaces")])
    }

    @Test func settledAccountProducesNoAction() {
        let id = id("0A")
        let item = remote(id, signedIn: earlier, updated: later)
        var state = SyncState()
        state.accounts[id] = .init(itemUpdatedAt: later, cookieDigest: "same")
        let actions = SyncPlanner.plan(local: [local(id, signedIn: earlier)], state: state, remote: [item],
                                       localCookieDigests: [id: "same"], now: later)
        #expect(actions == [])
    }

    @Test func twoMacsReachTheSameAccount() {
        let olderID = id("0A")
        let newerID = id("0B")
        var macs = [
            mac(local(olderID, signedIn: earlier)),
            mac(local(newerID, signedIn: later)),
        ]
        var remote: [AccountID: SyncedAccount] = [:]
        var now = later
        var quiet = 0
        for _ in 0..<24 {
            var changed = false
            for index in macs.indices {
                let actions = SyncPlanner.plan(local: macs[index].local, state: macs[index].state,
                                               remote: Array(remote.values), localCookieDigests: macs[index].digests,
                                               now: now)
                if !actions.isEmpty { changed = true }
                apply(&macs[index], remote: &remote, actions, now: now)
                now = now.addingTimeInterval(1)
            }
            quiet = changed ? 0 : quiet + 1
            if quiet == 2 { break }
        }
        #expect(quiet == 2)
        #expect(macs[0].local.map(\.id) == [newerID])
        #expect(macs[1].local.map(\.id) == [newerID])
    }

    @Test func planIsDeterministic() {
        let item = remote(id("0B"), signedIn: later, updated: later)
        let first = SyncPlanner.plan(local: [local(id("0A"), signedIn: earlier)], state: SyncState(), remote: [item],
                                    localCookieDigests: [:], now: later)
        let second = SyncPlanner.plan(local: [local(id("0A"), signedIn: earlier)], state: SyncState(), remote: [item],
                                     localCookieDigests: [:], now: later)
        #expect(first == second)
    }

    private struct Mac {
        var local: [AccountRecord]
        var state = SyncState()
        var digests: [AccountID: String] = [:]
    }

    private func mac(_ record: AccountRecord) -> Mac {
        Mac(local: [record], digests: [record.id: CookieDigest.sha256Hex(record.id.rawValue.uuidString)])
    }

    private func apply(_ mac: inout Mac, remote: inout [AccountID: SyncedAccount], _ actions: [SyncAction], now: Date) {
        for action in actions {
            switch action {
            case .export(let id):
                guard let record = mac.local.first(where: { $0.id == id }) else { continue }
                let value = id.rawValue.uuidString
                let item = SyncedAccount(account: id, teams: record.teams, addedAt: record.addedAt,
                                        signedInAt: record.signedInAt ?? record.addedAt, updatedAt: now,
                                        cookies: [cookie(value)])
                remote[id] = item
                let digest = CookieDigest.sha256Hex(value)
                mac.digests[id] = digest
                mac.state.accounts[id] = .init(itemUpdatedAt: now, cookieDigest: digest)
            case .importNew(let item), .updateCookies(let item):
                adopt(item, into: &mac)
            case .removeLocal(let id):
                mac.local.removeAll { $0.id == id }
                mac.state.accounts[id] = nil
                mac.digests[id] = nil
            case .replaceLocal(let loser, let winner):
                mac.local.removeAll { $0.id == loser }
                mac.state.accounts[loser] = nil
                mac.digests[loser] = nil
                adopt(winner, into: &mac)
            case .tombstone(let id):
                guard var item = remote[id] else { continue }
                item.removedAt = now
                item.updatedAt = now
                item.cookies = []
                remote[id] = item
            case .prune(let id):
                remote[id] = nil
            case .conflict:
                break
            }
        }
    }

    private func adopt(_ item: SyncedAccount, into mac: inout Mac) {
        mac.local.removeAll { $0.id == item.account }
        mac.local.append(AccountRecord(id: item.account, teams: item.teams, state: .active, addedAt: item.addedAt,
                                       signedInAt: item.signedInAt))
        let digest = CookieDigest.dCookie(in: item.cookies) ?? ""
        mac.digests[item.account] = digest
        mac.state.accounts[item.account] = .init(itemUpdatedAt: item.updatedAt, cookieDigest: digest)
    }

    private func id(_ suffix: String) -> AccountID {
        AccountID(rawValue: UUID(uuidString: "00000000-0000-4000-8000-0000000000\(suffix)")!)
    }

    private func team(_ id: TeamID, user: UserID? = nil, name: String = "GIF Monger") -> AccountRecord.Team {
        AccountRecord.Team(id: id, name: name, url: URL(string: "https://gif.slack.com/")!,
                          user: user ?? self.user, userName: "ada")
    }

    private func local(_ id: AccountID, signedIn: Date, user: UserID? = nil,
                      teams: [AccountRecord.Team]? = nil) -> AccountRecord {
        AccountRecord(id: id, teams: teams ?? [team(workspace, user: user)], state: .active, addedAt: signedIn,
                     signedInAt: signedIn)
    }

    private func remote(_ id: AccountID, signedIn: Date, updated: Date, removedAt: Date? = nil,
                       user: UserID? = nil) -> SyncedAccount {
        SyncedAccount(account: id, teams: [team(workspace, user: user)], addedAt: signedIn, signedInAt: signedIn,
                     updatedAt: updated, removedAt: removedAt, cookies: [cookie(id.rawValue.uuidString)])
    }

    private func cookie(_ value: String) -> SyncedCookie {
        SyncedCookie(name: "d", value: value, domain: ".slack.com", path: "/", expires: nil,
                    secure: true, httpOnly: true, sameSite: nil)
    }
}

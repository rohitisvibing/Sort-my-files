import Foundation
import Testing
@testable import SortCore

@Suite struct FileOperationTests {
    func plan(_ items: [DiscoveredItem], _ paths: [String], root: URL, transfer: TransferMode = .move,
              profile: ClassificationProfile? = nil) -> ExecutionPlan {
        var p = profile ?? ClassificationProfile(name: "T", mode: .automatic, categories: [])
        p.destination.transfer = transfer
        var proposals: [String: ClassificationProposal] = [:]
        for (i, item) in items.enumerated() { proposals[item.id] = proposal(item, path: paths[i]) }
        return OrganizationPlanner().plan(items: items, cards: [:], proposals: proposals, profile: p,
                                          destination: DestinationResolution(root: root))
    }

    @Test func movesAndUndoesExactly() async throws {
        let t = try TempDir(), env = try makeEnv()
        let a = try t.file("in/invoice.pdf", "invoice"), b = try t.file("in/photo.jpg", "photo")
        let dest = try t.dir("out")
        let items = [try item(a), try item(b)]
        let p = plan(items, ["Finance/Bills", "Media"], root: dest)
        let result = try await Executor(ledger: env.ledger).execute(p, jobID: nil, summary: "2 files")
        #expect(result.succeeded.count == 2)
        #expect(t.read("out/Finance/Bills/invoice.pdf") == "invoice")
        #expect(t.read("out/Media/photo.jpg") == "photo")
        #expect(!t.exists("in/invoice.pdf"))

        let outcome = try Undoer(ledger: env.ledger).undoBatch(result.batchID)
        #expect(outcome.restored == 2)
        #expect(outcome.problems.isEmpty)
        #expect(t.read("in/invoice.pdf") == "invoice")
        #expect(t.read("in/photo.jpg") == "photo")
        // Folders Sort created are gone again; the destination root stays.
        #expect(!t.exists("out/Finance"))
        #expect(!t.exists("out/Media"))
        #expect(t.exists("out"))
        #expect(try env.ledger.batch(result.batchID)?.state == .undone)
    }

    @Test func neverOverwritesExistingFiles() async throws {
        let t = try TempDir(), env = try makeEnv()
        try t.file("out/Docs/report.txt", "existing")
        let incoming = try t.file("in/report.txt", "incoming")
        let p = plan([try item(incoming)], ["Docs"], root: t.url.appendingPathComponent("out"))
        #expect(p.items[0].finalName == "report 2.txt")
        #expect(p.items[0].issues.contains(.nameConflict(resolvedName: "report 2.txt")))
        _ = try await Executor(ledger: env.ledger).execute(p, jobID: nil, summary: "")
        #expect(t.read("out/Docs/report.txt") == "existing")
        #expect(t.read("out/Docs/report 2.txt") == "incoming")
    }

    @Test func renameExclRefusesToClobber() throws {
        let t = try TempDir()
        let a = try t.file("a.txt", "a"), b = try t.file("b.txt", "b")
        #expect(throws: SortError.self) { try SafeFS.move(a, to: b, expectedHash: nil, isDirectory: false) }
        #expect(t.read("b.txt") == "b")
        #expect(t.read("a.txt") == "a")
    }

    @Test func exactDuplicateAtDestinationIsSkipped() throws {
        let t = try TempDir()
        try t.file("out/Docs/same.txt", "same")
        let incoming = try t.file("in/same.txt", "same")
        let p = plan([try item(incoming)], ["Docs"], root: t.url.appendingPathComponent("out"))
        #expect(p.items[0].status == .skipped)
        #expect(p.items[0].issues.contains(.exactDuplicateAtDestination))
        #expect(p.runnable.isEmpty)
    }

    @Test func duplicatesWithinBatchAreSkipped() throws {
        let t = try TempDir()
        let a = try t.file("in/a.txt", "dup"), b = try t.file("in/b.txt", "dup")
        let p = plan([try item(a), try item(b)], ["Docs", "Docs"], root: try t.dir("out"))
        #expect(p.runnable.count == 1)
    }

    @Test func partialFailureDoesNotBlockBatch() async throws {
        let t = try TempDir(), env = try makeEnv()
        let a = try t.file("in/a.txt", "a"), b = try t.file("in/b.txt", "b")
        let items = [try item(a), try item(b)]
        let p = plan(items, ["X", "Y"], root: try t.dir("out"))
        try FileManager.default.removeItem(at: a) // vanished after planning
        let result = try await Executor(ledger: env.ledger).execute(p, jobID: nil, summary: "")
        #expect(result.succeeded.count == 1)
        #expect(result.failed.count == 1)
        #expect(t.read("out/Y/b.txt") == "b")
    }

    @Test func copyModeKeepsOriginalsAndUndoTrashesCopy() async throws {
        let t = try TempDir(), env = try makeEnv()
        let a = try t.file("in/a.txt", "a")
        let p = plan([try item(a)], ["Copies"], root: try t.dir("out"), transfer: .copy)
        let result = try await Executor(ledger: env.ledger).execute(p, jobID: nil, summary: "")
        #expect(t.read("in/a.txt") == "a")
        #expect(t.read("out/Copies/a.txt") == "a")
        _ = try Undoer(ledger: env.ledger).undoBatch(result.batchID)
        #expect(!t.exists("out/Copies/a.txt"))
        #expect(t.read("in/a.txt") == "a")
    }

    @Test func undoRefusesModifiedFiles() async throws {
        let t = try TempDir(), env = try makeEnv()
        let a = try t.file("in/a.txt", "a")
        let result = try await Executor(ledger: env.ledger).execute(plan([try item(a)], ["X"], root: try t.dir("out")),
                                                                    jobID: nil, summary: "")
        try Data("changed content".utf8).write(to: t.url.appendingPathComponent("out/X/a.txt"))
        let outcome = try Undoer(ledger: env.ledger).undoBatch(result.batchID)
        #expect(outcome.restored == 0)
        #expect(outcome.problems.first?.error == .modifiedSinceOrganized("a.txt"))
        #expect(t.read("out/X/a.txt") == "changed content")
        // With explicit permission it goes back.
        let forced = try Undoer(ledger: env.ledger).undoBatch(result.batchID, options: .init(allowModified: true))
        #expect(forced.restored == 1)
        #expect(t.read("in/a.txt") == "changed content")
    }

    @Test func undoRefusesOccupiedOriginalPath() async throws {
        let t = try TempDir(), env = try makeEnv()
        let a = try t.file("in/a.txt", "a")
        let result = try await Executor(ledger: env.ledger).execute(plan([try item(a)], ["X"], root: try t.dir("out")),
                                                                    jobID: nil, summary: "")
        try t.file("in/a.txt", "new file")
        let outcome = try Undoer(ledger: env.ledger).undoBatch(result.batchID)
        #expect(outcome.problems.first?.error == .originalPathOccupied("a.txt"))
        #expect(t.read("in/a.txt") == "new file")
        let withSuffix = try Undoer(ledger: env.ledger).undoBatch(result.batchID, options: .init(restoreWithSuffixIfOccupied: true))
        #expect(withSuffix.restored == 1)
        #expect(t.read("in/a 2.txt") == "a")
        #expect(t.read("in/a.txt") == "new file")
    }

    @Test func undoKeepsFoldersThatContainOtherFiles() async throws {
        let t = try TempDir(), env = try makeEnv()
        let a = try t.file("in/a.txt", "a")
        let result = try await Executor(ledger: env.ledger).execute(plan([try item(a)], ["New"], root: try t.dir("out")),
                                                                    jobID: nil, summary: "")
        try t.file("out/New/someone-elses.txt", "x")
        _ = try Undoer(ledger: env.ledger).undoBatch(result.batchID)
        #expect(t.read("out/New/someone-elses.txt") == "x")
        #expect(t.read("in/a.txt") == "a")
    }

    @Test func recoveryReconcilesInterruptedMoves() throws {
        let t = try TempDir(), env = try makeEnv()
        let batch = try env.ledger.beginBatch(jobID: nil, summary: "", destination: nil, mode: .move)
        // Simulate: op logged as pending, rename happened, then crash.
        let src = try t.file("in/a.txt", "a")
        let dst = t.url.appendingPathComponent("out-a.txt")
        let op1 = try env.ledger.begin(batchID: batch, seq: 1, kind: .move, source: src, destination: dst,
                                       originalName: "a.txt", newName: "a.txt", category: nil, contentHash: nil)
        try FileManager.default.moveItem(at: src, to: dst)
        // Simulate: op logged, crash before anything happened.
        let src2 = try t.file("in/b.txt", "b")
        let op2 = try env.ledger.begin(batchID: batch, seq: 2, kind: .move, source: src2,
                                       destination: t.url.appendingPathComponent("out-b.txt"),
                                       originalName: "b.txt", newName: "b.txt", category: nil, contentHash: nil)
        #expect(try Recovery(ledger: env.ledger).reconcile() == 2)
        let ops = try env.ledger.operations(batchID: batch)
        #expect(ops.first { $0.id == op1 }?.state == .done)
        #expect(ops.first { $0.id == op2 }?.state == .failed)
        #expect(t.read("in/b.txt") == "b")
        // And the recovered move can be undone.
        _ = try Undoer(ledger: env.ledger).undoBatch(batch)
        #expect(t.read("in/a.txt") == "a")
    }

    @Test func movesRepositoryAsOneUnit() async throws {
        let t = try TempDir(), env = try makeEnv()
        try t.file("drop/myrepo/.git/HEAD", "ref")
        try t.file("drop/myrepo/src/main.swift", "print()")
        try t.file("drop/notes.txt", "notes")
        let result = try await DiscoveryService().discover([t.url.appendingPathComponent("drop")], options: DiscoveryOptions())
        #expect(result.items.count == 2)
        let repo = try #require(result.items.first { $0.kind == .logicalUnit })
        #expect(repo.unitKind == .gitRepository)
        let p = plan(result.items, result.items.map { $0.kind == .logicalUnit ? "Code" : "Notes" }, root: try t.dir("out"))
        _ = try await Executor(ledger: env.ledger).execute(p, jobID: nil, summary: "")
        #expect(t.read("out/Code/myrepo/src/main.swift") == "print()")
        #expect(t.exists("out/Code/myrepo/.git/HEAD"))
    }
}

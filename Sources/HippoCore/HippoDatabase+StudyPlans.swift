import Foundation

/// Study plans with their steps. Purely additive tables.
extension HippoDatabase {
    func migrateStudyPlanTables() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS study_plans (
                id              TEXT PRIMARY KEY,
                title           TEXT NOT NULL,
                collection_id   TEXT NOT NULL DEFAULT '',
                scope_summary   TEXT NOT NULL DEFAULT '',
                exam_goal_id    TEXT,
                exam_date       REAL,
                minutes_per_day INTEGER NOT NULL DEFAULT 60,
                model_used      TEXT NOT NULL DEFAULT '',
                created_at      REAL NOT NULL,
                updated_at      REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS study_plan_steps (
                id                 TEXT PRIMARY KEY,
                plan_id            TEXT NOT NULL,
                sort_order         INTEGER NOT NULL,
                title              TEXT NOT NULL,
                summary            TEXT NOT NULL DEFAULT '',
                key_topics_json    TEXT NOT NULL DEFAULT '[]',
                document_refs_json TEXT NOT NULL DEFAULT '[]',
                estimated_minutes  INTEGER NOT NULL DEFAULT 30,
                target_date        REAL,
                manual_done        INTEGER NOT NULL DEFAULT 0,
                FOREIGN KEY(plan_id) REFERENCES study_plans(id) ON DELETE CASCADE
            );
            CREATE INDEX IF NOT EXISTS idx_study_plan_steps_plan ON study_plan_steps(plan_id, sort_order);
            -- A plan is listed among the artifacts under the same id; archive and trash are kept there.
            CREATE TRIGGER IF NOT EXISTS study_plan_artifact_deleted AFTER DELETE ON study_artifacts BEGIN
                DELETE FROM study_plan_steps WHERE plan_id = OLD.id;
                DELETE FROM study_plans WHERE id = OLD.id;
            END;
        """)
    }

    /// Saves the plan and exactly its steps.
    public func saveStudyPlan(_ plan: StudyPlan) throws {
        let encoder = JSONEncoder()
        func json(_ value: some Encodable) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        try transaction {
            try run("""
                INSERT INTO study_plans (id, title, collection_id, scope_summary, exam_goal_id, exam_date, minutes_per_day, model_used, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET title = excluded.title, collection_id = excluded.collection_id, scope_summary = excluded.scope_summary,
                    exam_goal_id = excluded.exam_goal_id, exam_date = excluded.exam_date, minutes_per_day = excluded.minutes_per_day,
                    model_used = excluded.model_used, updated_at = excluded.updated_at
            """, [.text(plan.id), .text(plan.title), .text(plan.collectionID), .text(plan.scopeSummary), plan.examGoalID.map { .text($0) } ?? .null,
                  plan.examDate.map { .double($0) } ?? .null, .int(plan.minutesPerDay), .text(plan.modelUsed), .double(plan.createdAt), .double(plan.updatedAt)])
            try run("DELETE FROM study_plan_steps WHERE plan_id = ?", [.text(plan.id)])
            for (i, step) in plan.steps.enumerated() {
                try run("""
                    INSERT INTO study_plan_steps (id, plan_id, sort_order, title, summary, key_topics_json, document_refs_json, estimated_minutes, target_date, manual_done)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(step.id), .text(plan.id), .int(i), .text(step.title), .text(step.summary), .text(try json(step.keyTopics)), .text(try json(step.documents)),
                      .int(step.estimatedMinutes), step.targetDate.map { .double($0) } ?? .null, .int(step.manualDone ? 1 : 0)])
            }
        }
    }

    /// Newest first.
    public func listStudyPlans() throws -> [StudyPlan] {
        let decoder = JSONDecoder()
        var steps: [String: [StudyPlanStep]] = [:]
        try query("""
            SELECT plan_id, id, title, summary, key_topics_json, document_refs_json, estimated_minutes, target_date, manual_done
            FROM study_plan_steps ORDER BY plan_id, sort_order
        """) { stmt in
            steps[colText(stmt, 0), default: []].append(StudyPlanStep(
                id: colText(stmt, 1), title: colText(stmt, 2), summary: colText(stmt, 3),
                keyTopics: (try? decoder.decode([String].self, from: Data(colText(stmt, 4).utf8))) ?? [],
                documents: (try? decoder.decode([StudyPlanDocumentRef].self, from: Data(colText(stmt, 5).utf8))) ?? [],
                estimatedMinutes: colInt(stmt, 6), targetDate: colOptionalDouble(stmt, 7), manualDone: colInt(stmt, 8) != 0
            ))
        }
        var plans: [StudyPlan] = []
        try query("""
            SELECT id, title, collection_id, scope_summary, exam_goal_id, exam_date, minutes_per_day, model_used, created_at, updated_at
            FROM study_plans ORDER BY updated_at DESC
        """) { stmt in
            let goal = colText(stmt, 4)
            plans.append(StudyPlan(
                id: colText(stmt, 0), title: colText(stmt, 1), collectionID: colText(stmt, 2), scopeSummary: colText(stmt, 3), examGoalID: goal.isEmpty ? nil : goal,
                examDate: colOptionalDouble(stmt, 5), minutesPerDay: colInt(stmt, 6), createdAt: colDouble(stmt, 8), updatedAt: colDouble(stmt, 9),
                modelUsed: colText(stmt, 7), steps: steps[colText(stmt, 0)] ?? []
            ))
        }
        return plans
    }

    public func studyPlan(id: String) throws -> StudyPlan? { try listStudyPlans().first { $0.id == id } }

    public func deleteStudyPlan(id: String) throws {
        try run("DELETE FROM study_plan_steps WHERE plan_id = ?", [.text(id)])
        try run("DELETE FROM study_plans WHERE id = ?", [.text(id)])
    }

    /// A removed duplicate is replaced by the copy that stays.
    func transferPlanReferences(from old: String, to new: String) throws {
        try run("UPDATE study_plan_steps SET document_refs_json = REPLACE(document_refs_json, ?, ?) WHERE instr(document_refs_json, ?) > 0", [.text(old), .text(new), .text(old)])
    }

    // MARK: Data of the topic map

    struct CorpusChunkRow {
        var documentID: String
        var page: Int
        var breadcrumb: String
        var beginning: String
        var length: Int
        var isFirst: Bool
    }

    /// Headings of all passages and the beginning of the first ones; the whole text is not needed.
    func corpusRows(documentIDs: Set<String>) throws -> [CorpusChunkRow] {
        var rows: [CorpusChunkRow] = []
        try query("""
            SELECT document_id, page_number, breadcrumb, CASE WHEN chunk_index < 14 THEN substr(content, 1, 420) ELSE '' END, length(content), chunk_index
            FROM chunks ORDER BY document_id, chunk_index
        """) { stmt in
            let id = colText(stmt, 0)
            guard documentIDs.contains(id) else { return }
            rows.append(CorpusChunkRow(documentID: id, page: colInt(stmt, 1), breadcrumb: colText(stmt, 2), beginning: colText(stmt, 3), length: colInt(stmt, 4),
                                       isFirst: colInt(stmt, 5) == 0))
        }
        return rows
    }

    func cardCounts() throws -> [String: Int] {
        var out: [String: Int] = [:]
        try query("SELECT document_id, COUNT(*) FROM study_cards WHERE document_id <> '' GROUP BY document_id") { out[colText($0, 0)] = colInt($0, 1) }
        return out
    }
}

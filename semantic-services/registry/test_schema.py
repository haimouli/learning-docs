"""Exercise registry/schema.sql on a real PostgreSQL: the full workflow, the guards, and compare-and-set activation.

Run:  python registry/test_schema.py
Requires: pgserver, psycopg  (pip install pgserver "psycopg[binary]")
"""
import hashlib
import json
import os
import shutil
import sys
import tempfile

import pgserver
import psycopg

HERE = os.path.dirname(os.path.abspath(__file__))
failures = []


def digest(text):
    return "sha256:" + hashlib.sha256(text.encode()).hexdigest()


def check(label, ok):
    print(f"  {'ok  ' if ok else 'FAIL'} {label}")
    if not ok:
        failures.append(label)


def raises(conn, label, fn, fragment):
    """The statement must fail inside a savepoint with a message containing `fragment`."""
    try:
        with conn.transaction():
            fn()
    except psycopg.Error as e:
        check(label, fragment in str(e))
        return
    check(label + " (no error raised)", False)


tmp = tempfile.mkdtemp(prefix="registry-test-")
srv = pgserver.get_server(tmp, cleanup_mode="stop")
try:
    conn = psycopg.connect(srv.get_uri(), autocommit=True)
    conn.execute(open(os.path.join(HERE, "schema.sql"), encoding="utf-8").read())
    conn.execute("SET search_path = registry, public")
    q = lambda sql, *a: conn.execute(sql, a).fetchall()
    one = lambda sql, *a: conn.execute(sql, a).fetchone()[0]
    actor = lambda who: conn.execute("SELECT set_config('registry.actor', %s, false)", (who,))

    print("\n== hierarchy and product")
    bank = one("INSERT INTO org_unit (stable_id, kind, slug, name) VALUES ('bnk_dbk','BANK','dbk','Dummy Bank') RETURNING id")
    lob = one("INSERT INTO org_unit (stable_id, kind, parent_id, slug, name) VALUES ('lob_cb','LOB',%s,'cb','Consumer Banking') RETURNING id", bank)
    slob = one("INSERT INTO org_unit (stable_id, kind, parent_id, slug, name) VALUES ('slob_cb_retail','SUB_LOB',%s,'retail','Retail') RETURNING id", lob)
    dom = one("INSERT INTO org_unit (stable_id, kind, parent_id, slug, name) VALUES ('dom_txn','DOMAIN',%s,'transactions','Transactions') RETURNING id", slob)
    raises(conn, "a non-bank org unit needs a parent",
           lambda: conn.execute("INSERT INTO org_unit (stable_id, kind, slug, name) VALUES ('x','LOB','x','x')"), "org_parent_rule")
    raises(conn, "a product must belong to a DOMAIN org unit",
           lambda: conn.execute("INSERT INTO data_product (stable_id, domain_id, slug, name, created_by) VALUES ('dp_bad',%s,'bad','Bad','a')", (lob,)),
           "violates foreign key")
    prod = one("INSERT INTO data_product (stable_id, domain_id, slug, name, created_by) VALUES ('dp_posted_transactions',%s,'posted','Posted Transactions','alice') RETURNING id", dom)
    prod2 = one("INSERT INTO data_product (stable_id, domain_id, slug, name, created_by) VALUES ('dp_accounts',%s,'accounts','Accounts','bob') RETURNING id", dom)
    check("product registered under a domain", prod is not None)

    print("\n== change lifecycle: DRAFT -> IN_PROGRESS -> SUBMITTED -> APPROVAL_PENDING -> APPROVED -> PUBLISHED")
    actor("alice")
    chg = one("INSERT INTO change_request (product_id, title, created_by, owner_group) VALUES (%s,'Add amount rules','alice','transactions-data-owners') RETURNING id", prod)
    check("new change starts in DRAFT", one("SELECT state FROM change_request WHERE id=%s", chg) == "DRAFT")
    check("change key is generated", one("SELECT key FROM change_request WHERE id=%s", chg).startswith("CHG-"))

    shapes = one("INSERT INTO artifact (kind, product_id, name) VALUES ('SHAPES',%s,'transactions.shapes') RETURNING id", prod)
    model = one("INSERT INTO artifact (kind, product_id, name) VALUES ('SEMANTIC_MODEL',%s,'posted_transactions') RETURNING id", prod)
    raises(conn, "artifact identity is unique per kind, product, and name",
           lambda: conn.execute("INSERT INTO artifact (kind, product_id, name) VALUES ('SHAPES',%s,'transactions.shapes')", (prod,)), "artifact_identity")

    def set_state(cid, state, ver, **extra):
        sets = ["state=%s", "row_version=%s"]
        vals = [state, ver]
        for k, v in extra.items():
            sets.append(f"{k}=%s")
            vals.append(v)
        conn.execute(f"UPDATE change_request SET {', '.join(sets)} WHERE id=%s", (*vals, cid))

    def put_item(cid, aid, op, text):
        conn.execute(
            "INSERT INTO change_item (change_id, artifact_id, op, content_text, content, content_digest) VALUES (%s,%s,%s,%s,%s,%s) "
            "ON CONFLICT (change_id, artifact_id) DO UPDATE SET content_text=EXCLUDED.content_text, content=EXCLUDED.content, content_digest=EXCLUDED.content_digest",
            (cid, aid, op, text, json.dumps({"text": text}), digest(text)))

    raises(conn, "DRAFT cannot jump to APPROVED", lambda: set_state(chg, "APPROVED", 2), "illegal change transition")
    put_item(chg, shapes, "CREATE", "shape v1")
    set_state(chg, "IN_PROGRESS", 2)
    put_item(chg, model, "CREATE", "model v1")
    check("items are editable while IN_PROGRESS", True)

    rev1_digest = digest("shape v1|model v1")
    rev1 = one("INSERT INTO change_revision (change_id, revision_no, digest, submitted_by) VALUES (%s,1,%s,'alice') RETURNING id", chg, rev1_digest)
    conn.execute("INSERT INTO change_revision_item SELECT %s, artifact_id, op, base_version_id, content_text, content, content_digest FROM change_item WHERE change_id=%s", (rev1, chg))
    set_state(chg, "SUBMITTED", 3, current_revision_id=rev1)
    raises(conn, "items are locked after submit", lambda: put_item(chg, shapes, "UPDATE", "sneaky edit"), "locked in state SUBMITTED")
    raises(conn, "a submitted revision is frozen",
           lambda: conn.execute("UPDATE change_revision SET digest=%s WHERE id=%s", (digest("x"), rev1)), "frozen")

    conn.execute("INSERT INTO validation_run (change_id, revision_id, gate, status, tool_versions) VALUES (%s,%s,'ossie.schema','PASSED','{\"ossie\":\"0.3.0.dev0\"}')", (chg, rev1))
    raises(conn, "one result per revision and gate",
           lambda: conn.execute("INSERT INTO validation_run (change_id, revision_id, gate) VALUES (%s,%s,'ossie.schema')", (chg, rev1)), "validation_run_revision_gate")

    set_state(chg, "APPROVAL_PENDING", 4)
    req = one("INSERT INTO approval_requirement (change_id, revision_id, required_role, scope_product_id, reason) VALUES (%s,%s,'DATA_OWNER',%s,'Owner approval for a product change') RETURNING id", chg, rev1, prod)
    check("pending approvals worklist shows the requirement", len(q("SELECT 1 FROM pending_approvals WHERE requirement_id=%s", req)) == 1)
    raises(conn, "the submitter cannot approve their own revision",
           lambda: conn.execute("INSERT INTO approval_decision (requirement_id, revision_id, decided_by, decision) VALUES (%s,%s,'alice','APPROVED')", (req, rev1)),
           "submitter cannot decide")

    # A request for changes sends it back, and a new revision invalidates the earlier approval work.
    actor("carol")
    conn.execute("INSERT INTO approval_decision (requirement_id, revision_id, decided_by, decision, comment) VALUES (%s,%s,'carol','CHANGES_REQUESTED','tighten the rule')", (req, rev1))
    set_state(chg, "CHANGES_REQUESTED", 5)
    conn.execute("UPDATE approval_requirement SET status='VOID' WHERE id=%s", (req,))
    actor("alice")
    set_state(chg, "IN_PROGRESS", 6)
    put_item(chg, shapes, "UPDATE", "shape v2")
    rev2 = one("INSERT INTO change_revision (change_id, revision_no, digest, submitted_by) VALUES (%s,2,%s,'alice') RETURNING id", chg, digest("shape v2|model v1"))
    conn.execute("INSERT INTO change_revision_item SELECT %s, artifact_id, op, base_version_id, content_text, content, content_digest FROM change_item WHERE change_id=%s", (rev2, chg))
    set_state(chg, "SUBMITTED", 7, current_revision_id=rev2)
    set_state(chg, "APPROVAL_PENDING", 8)
    req2 = one("INSERT INTO approval_requirement (change_id, revision_id, required_role, scope_product_id, reason) VALUES (%s,%s,'DATA_OWNER',%s,'Owner approval') RETURNING id", chg, rev2, prod)
    raises(conn, "a decision must match its requirement's revision",
           lambda: conn.execute("INSERT INTO approval_decision (requirement_id, revision_id, decided_by, decision) VALUES (%s,%s,'carol','APPROVED')", (req2, rev1)),
           "does not match")
    actor("carol")
    conn.execute("INSERT INTO approval_decision (requirement_id, revision_id, decided_by, decision) VALUES (%s,%s,'carol','APPROVED')", (req2, rev2))
    raises(conn, "a decision cannot be altered",
           lambda: conn.execute("UPDATE approval_decision SET decision='REJECTED' WHERE requirement_id=%s", (req2,)), "frozen")
    conn.execute("UPDATE approval_requirement SET status='SATISFIED' WHERE id=%s", (req2,))
    set_state(chg, "APPROVED", 9)

    # Registration: approved items become immutable versions.
    conn.execute(
        "INSERT INTO artifact_version (artifact_id, version, content_text, content, digest, registered_from) "
        "SELECT artifact_id, 1, content_text, content, content_digest, revision_id FROM change_revision_item WHERE revision_id=%s", (rev2,))
    check("two immutable versions registered", one("SELECT count(*) FROM artifact_version") == 2)
    raises(conn, "registered content cannot change",
           lambda: conn.execute("UPDATE artifact_version SET content_text='tampered' WHERE artifact_id=%s", (shapes,)), "immutable")
    raises(conn, "registered versions cannot be deleted", lambda: conn.execute("DELETE FROM artifact_version"), "frozen")
    check("current_artifact shows the approved versions", one("SELECT count(*) FROM current_artifact") == 2)

    print("\n== release, release approval, and compare-and-set activation")
    vids = [r[0] for r in q("SELECT id FROM artifact_version")]
    rel_a = one("INSERT INTO release (env, status, created_by) VALUES ('prod','VERIFIED','release-bot') RETURNING id")
    rel_b = one("INSERT INTO release (env, status, created_by) VALUES ('prod','VERIFIED','release-bot') RETURNING id")
    for rel in (rel_a, rel_b):
        for v in vids:
            conn.execute("INSERT INTO release_item VALUES (%s,%s)", (rel, v))
    ev = one("SELECT row_version FROM environment WHERE env='prod'")
    raises(conn, "a production release needs a release approval",
           lambda: conn.execute("SELECT activate_release('prod', %s, %s, 'release-bot')", (rel_a, ev)), "needs a release approval")
    conn.execute("INSERT INTO release_approval (release_id, approver, decision) VALUES (%s,'rita','APPROVED'), (%s,'rita','APPROVED')", (rel_a, rel_b))
    won = one("SELECT activate_release('prod', %s, %s, 'release-bot')", rel_a, ev)
    lost = one("SELECT activate_release('prod', %s, %s, 'release-bot')", rel_b, ev)
    check("the first activation wins", won is True)
    check("a concurrent activation with a stale version loses", lost is False)
    check("active release pointer is the winner", one("SELECT active_release_id FROM environment WHERE env='prod'") == rel_a)
    check("change became PUBLISHED", one("SELECT state FROM change_request WHERE id=%s", chg) == "PUBLISHED")
    check("versions became PUBLISHED", one("SELECT count(*) FROM artifact_version WHERE status='PUBLISHED'") == 2)
    raises(conn, "a PUBLISHED change is terminal", lambda: set_state(chg, "CANCELLED", 11, cancel_reason="late"), "illegal change transition")

    print("\n== editing a published artifact: v2 is approved, v1 stays live until v2 is released, then v1 goes inactive")
    actor("alice")
    v1_shapes = one("SELECT id FROM artifact_version WHERE artifact_id=%s AND version=1", shapes)
    v1_model = one("SELECT id FROM artifact_version WHERE artifact_id=%s AND version=1", model)
    row = conn.execute("SELECT status, published_at, inactive_at FROM artifact_version WHERE id=%s", (v1_shapes,)).fetchone()
    check("v1 is live with a published date and no inactive date", row[0] == "PUBLISHED" and row[1] is not None and row[2] is None)
    first_published = row[1]

    c_edit = one("INSERT INTO change_request (product_id, title, created_by, owner_group) VALUES (%s,'Tighten shape','alice','g') RETURNING id", prod)
    set_state(c_edit, "IN_PROGRESS", 2)
    conn.execute(
        "INSERT INTO change_item (change_id, artifact_id, op, base_version_id, content_text, content, content_digest) VALUES (%s,%s,'UPDATE',%s,'shape v3',%s,%s)",
        (c_edit, shapes, v1_shapes, json.dumps({"text": "shape v3"}), digest("shape v3")))
    rev3 = one("INSERT INTO change_revision (change_id, revision_no, digest, submitted_by) VALUES (%s,1,%s,'alice') RETURNING id", c_edit, digest("shape v3"))
    conn.execute("INSERT INTO change_revision_item SELECT %s, artifact_id, op, base_version_id, content_text, content, content_digest FROM change_item WHERE change_id=%s", (rev3, c_edit))
    set_state(c_edit, "SUBMITTED", 3, current_revision_id=rev3)
    set_state(c_edit, "APPROVAL_PENDING", 4)
    rq3 = one("INSERT INTO approval_requirement (change_id, revision_id, required_role, scope_product_id, reason) VALUES (%s,%s,'DATA_OWNER',%s,'Owner approval') RETURNING id", c_edit, rev3, prod)
    actor("carol")
    conn.execute("INSERT INTO approval_decision (requirement_id, revision_id, decided_by, decision) VALUES (%s,%s,'carol','APPROVED')", (rq3, rev3))
    conn.execute("UPDATE approval_requirement SET status='SATISFIED' WHERE id=%s", (rq3,))
    set_state(c_edit, "APPROVED", 5)
    v2_shapes = one(
        "INSERT INTO artifact_version (artifact_id, version, content_text, content, digest, registered_from) "
        "SELECT artifact_id, 2, content_text, content, content_digest, revision_id FROM change_revision_item WHERE revision_id=%s RETURNING id", rev3)
    check("v2 registers as APPROVED and v1 is untouched", one("SELECT status FROM artifact_version WHERE id=%s", v2_shapes) == "APPROVED"
          and one("SELECT status FROM artifact_version WHERE id=%s", v1_shapes) == "PUBLISHED")
    check("live_artifact still shows v1", one("SELECT version FROM live_artifact WHERE artifact_id=%s", shapes) == 1)
    check("current_artifact (the baseline for the next edit) shows v2", one("SELECT version FROM current_artifact WHERE artifact_id=%s", shapes) == 2)

    rel_c = one("INSERT INTO release (env, status, created_by) VALUES ('prod','VERIFIED','release-bot') RETURNING id")
    conn.execute("INSERT INTO release_item VALUES (%s,%s), (%s,%s)", (rel_c, v2_shapes, rel_c, v1_model))
    conn.execute("INSERT INTO release_approval (release_id, approver, decision) VALUES (%s,'rita','APPROVED')", (rel_c,))
    ev = one("SELECT row_version FROM environment WHERE env='prod'")
    check("activating the release containing v2 succeeds", one("SELECT activate_release('prod', %s, %s, 'release-bot')", rel_c, ev) is True)
    v1 = conn.execute("SELECT status, inactive_at, superseded_by FROM artifact_version WHERE id=%s", (v1_shapes,)).fetchone()
    v2 = conn.execute("SELECT status, published_at, inactive_at FROM artifact_version WHERE id=%s", (v2_shapes,)).fetchone()
    check("v1 is now SUPERSEDED with an inactive date", v1[0] == "SUPERSEDED" and v1[1] is not None)
    check("v1 points at the version that replaced it", v1[2] == v2_shapes)
    check("v2 is PUBLISHED with a published date and no inactive date", v2[0] == "PUBLISHED" and v2[1] is not None and v2[2] is None)
    check("an unchanged artifact stays live", one("SELECT status FROM artifact_version WHERE id=%s", v1_model) == "PUBLISHED")
    check("the replaced release records when it was deactivated", one("SELECT deactivated_at IS NOT NULL FROM release WHERE id=%s", rel_a))
    check("the edit change became PUBLISHED", one("SELECT state FROM change_request WHERE id=%s", c_edit) == "PUBLISHED")
    check("live_artifact now shows v2", one("SELECT version FROM live_artifact WHERE artifact_id=%s", shapes) == 2)

    ev = one("SELECT row_version FROM environment WHERE env='prod'")
    check("rolling back to the retained earlier release succeeds", one("SELECT activate_release('prod', %s, %s, 'release-bot')", rel_a, ev) is True)
    v1 = conn.execute("SELECT status, published_at, inactive_at FROM artifact_version WHERE id=%s", (v1_shapes,)).fetchone()
    v2 = conn.execute("SELECT status, inactive_at, superseded_by FROM artifact_version WHERE id=%s", (v2_shapes,)).fetchone()
    check("after rollback v1 is live again and keeps its first published date", v1[0] == "PUBLISHED" and v1[2] is None and v1[1] == first_published)
    check("after rollback v2 is inactive, dated, and points at v1", v2[0] == "SUPERSEDED" and v2[1] is not None and v2[2] == v1_shapes)
    raises(conn, "a version cannot become inactive without a date",
           lambda: conn.execute("UPDATE artifact_version SET status='RETIRED' WHERE id=%s", (v1_model,)), "inactive_has_date")

    print("\n== other paths")
    actor("alice")
    c2 = one("INSERT INTO change_request (product_id, title, created_by, owner_group) VALUES (%s,'Abandoned','alice','g') RETURNING id", prod2)
    raises(conn, "cancel requires a reason", lambda: set_state(c2, "CANCELLED", 2), "cancel reason is required")
    set_state(c2, "CANCELLED", 2, cancel_reason="No longer needed")
    check("a draft can be cancelled", one("SELECT state FROM change_request WHERE id=%s", c2) == "CANCELLED")
    raises(conn, "a cancelled change is terminal", lambda: set_state(c2, "IN_PROGRESS", 3), "illegal change transition")
    c3 = one("INSERT INTO change_request (product_id, title, created_by, owner_group) VALUES (%s,'Stale','alice','g') RETURNING id", prod2)
    raises(conn, "a stale concurrent update is rejected", lambda: set_state(c3, "IN_PROGRESS", 5), "stale update")
    raises(conn, "SUBMITTED needs a submitted revision",
           lambda: (set_state(c3, "IN_PROGRESS", 2), set_state(c3, "SUBMITTED", 3)), "requires a submitted revision")

    print("\n== audit trail")
    trail = q("SELECT from_state, to_state, actor FROM audit_event WHERE change_id=%s ORDER BY id", chg)
    check("every transition was audited in order", [t[1] for t in trail] == [
        "IN_PROGRESS", "SUBMITTED", "APPROVAL_PENDING", "CHANGES_REQUESTED", "IN_PROGRESS", "SUBMITTED", "APPROVAL_PENDING", "APPROVED", "PUBLISHED"])
    raises(conn, "the audit log is append-only", lambda: conn.execute("DELETE FROM audit_event"), "frozen")
finally:
    srv.cleanup()
    shutil.rmtree(tmp, ignore_errors=True)

print()
if failures:
    print(f"{len(failures)} check(s) failed")
    sys.exit(1)
print("All registry checks passed")

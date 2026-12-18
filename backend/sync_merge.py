"""
Two-way merge helpers for synchronizing Mac desktop SQLite/slides with the Mobile app over Wi-Fi.
Ensures items created on either device (assignments, bookmarks, page pins/notes, marks,
attendance, timetable, AI settings, missed quiz topics, and courses) are preserved together.
"""

from __future__ import annotations

import json
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List

from backend.config import Config
from backend.db import Database


def _parse_ts(val: Any) -> str:
    return str(val or "").strip()


def merge_courses_trees(server_courses: Dict[str, Any], client_courses: Dict[str, Any]) -> Dict[str, Any]:
    """Union-merge nested semester -> subject -> unit -> class -> files trees."""
    merged: Dict[str, Any] = json.loads(json.dumps(server_courses or {}))
    for sem, subjects in (client_courses or {}).items():
        if not isinstance(subjects, dict):
            continue
        dst_sem = merged.setdefault(sem, {})
        if not isinstance(dst_sem, dict):
            continue
        for subj_key, subj_obj in subjects.items():
            if not isinstance(subj_obj, dict):
                continue
            if subj_key not in dst_sem or not isinstance(dst_sem[subj_key], dict):
                dst_sem[subj_key] = json.loads(json.dumps(subj_obj))
                continue
            dst_subj = dst_sem[subj_key]
            for meta_k in ("id", "code", "title"):
                if not dst_subj.get(meta_k) and subj_obj.get(meta_k):
                    dst_subj[meta_k] = subj_obj[meta_k]
            src_units = subj_obj.get("units") or {}
            dst_units = dst_subj.setdefault("units", {})
            if isinstance(src_units, dict) and isinstance(dst_units, dict):
                for unit_name, classes in src_units.items():
                    if not isinstance(classes, list):
                        continue
                    if unit_name not in dst_units or not isinstance(dst_units[unit_name], list):
                        dst_units[unit_name] = json.loads(json.dumps(classes))
                        continue
                    existing_paths = {
                        f.get("path")
                        for c in dst_units[unit_name]
                        if isinstance(c, dict)
                        for f in (c.get("files") or [])
                        if isinstance(f, dict) and f.get("path")
                    }
                    by_class_no = {
                        c.get("class_no"): c
                        for c in dst_units[unit_name]
                        if isinstance(c, dict) and c.get("class_no") is not None
                    }
                    for c in classes:
                        if not isinstance(c, dict):
                            continue
                        new_files = [
                            f for f in (c.get("files") or [])
                            if isinstance(f, dict) and f.get("path") and f["path"] not in existing_paths
                        ]
                        if not new_files:
                            continue
                        cno = c.get("class_no")
                        if cno in by_class_no:
                            by_class_no[cno].setdefault("files", []).extend(new_files)
                        else:
                            cloned = dict(c)
                            cloned["files"] = new_files
                            dst_units[unit_name].append(cloned)
                        for f in new_files:
                            existing_paths.add(f["path"])
    return merged


def list_relative_pdf_paths(slides_dir: Path) -> List[str]:
    if not slides_dir.exists():
        return []
    out: List[str] = []
    for pdf in sorted(slides_dir.rglob("*.pdf")):
        if pdf.is_file():
            out.append(pdf.relative_to(slides_dir).as_posix())
    return out


def perform_two_way_sync(
    db: Database,
    config: Config,
    ai_service: Any,
    payload: Dict[str, Any],
) -> Dict[str, Any]:
    """Merge incoming mobile payload with server DB & slides, returning unified state."""
    # 1. Profile (fill missing fields / keep non-empty)
    client_prof = payload.get("profile")
    server_prof = db.get_profile() or {}
    if isinstance(client_prof, dict) and client_prof:
        merged_prof = dict(server_prof)
        for k in ("name", "srn", "prn", "branch", "semester", "section", "campus", "email"):
            if (not merged_prof.get(k)) and client_prof.get(k):
                merged_prof[k] = client_prof[k]
        if merged_prof:
            db.save_profile(merged_prof)

    # 2. Courses tree
    courses_data: Dict[str, Any] = {}
    c_file = ai_service._find_courses_json()
    if c_file and Path(c_file).is_file():
        try:
            courses_data = json.loads(Path(c_file).read_text(encoding="utf-8"))
        except Exception:
            courses_data = {}
    client_courses = payload.get("courses")
    if isinstance(client_courses, dict) and client_courses:
        courses_data = merge_courses_trees(courses_data, client_courses)
        target_courses = Path(c_file) if c_file else config.courses_json
        target_courses.write_text(json.dumps(courses_data, indent=2), encoding="utf-8")

    # 3. Assignments (union by id AND fallback signature; newer updated_at wins on same id)
    server_asgs = db.get_assignments()
    by_id = {str(a.get("id")): a for a in server_asgs if a.get("id")}
    by_sig = {
        f"{(a.get('title') or '').strip().lower()}|{(a.get('subject') or '').strip().lower()}|{(a.get('due_date') or '').strip()}": a
        for a in server_asgs
    }
    for item in (payload.get("assignments") or []):
        if not isinstance(item, dict) or not item.get("title"):
            continue
        aid = str(item.get("id") or "").strip()
        sig = f"{str(item.get('title') or '').strip().lower()}|{str(item.get('subject') or '').strip().lower()}|{str(item.get('due_date') or '').strip()}"
        existing = by_id.get(aid) or by_sig.get(sig)
        c_ts = _parse_ts(item.get("updated_at") or item.get("created_at"))
        if not existing:
            new_id = aid or f"mob_{abs(hash(sig))}"
            db.save_assignment(
                assignment_id=new_id,
                title=str(item.get("title")).strip(),
                subject=str(item.get("subject") or "General").strip(),
                due_date=str(item.get("due_date") or "").strip(),
                priority=str(item.get("priority") or "medium").lower(),
                status=str(item.get("status") or "pending").lower(),
                notes=str(item.get("notes") or "").strip(),
                updated_at=c_ts or None,
            )
        else:
            s_ts = _parse_ts(existing.get("updated_at") or existing.get("created_at"))
            # If client timestamp is strictly newer (or status toggled on mobile), apply client
            if c_ts and (not s_ts or c_ts > s_ts):
                db.save_assignment(
                    assignment_id=str(existing["id"]),
                    title=str(item.get("title")).strip(),
                    subject=str(item.get("subject") or existing.get("subject") or "General").strip(),
                    due_date=str(item.get("due_date") or existing.get("due_date") or "").strip(),
                    priority=str(item.get("priority") or existing.get("priority") or "medium").lower(),
                    status=str(item.get("status") or existing.get("status") or "pending").lower(),
                    notes=str(item.get("notes") or "").strip(),
                    updated_at=c_ts,
                )

    # 4. Bookmarks (union by file_path)
    existing_bms = {b["file_path"]: b for b in db.get_bookmarks()}
    for bm in (payload.get("bookmarks") or []):
        if not isinstance(bm, dict) or not bm.get("file_path"):
            continue
        fp = str(bm["file_path"]).strip()
        if fp not in existing_bms:
            db.add_bookmark(
                file_path=fp,
                title=str(bm.get("title") or Path(fp).name),
                page_number=int(bm.get("page_number") or 1),
                notes=str(bm.get("notes") or ""),
                breadcrumb=str(bm.get("breadcrumb") or ""),
            )

    # 5. Per-Page Slide Pins & Sticky Notes (merge by file_path + page_number)
    existing_pn = {(n["file_path"].lower(), int(n["page_number"])): n for n in db.get_page_notes()}
    for pn in (payload.get("page_notes") or []):
        if not isinstance(pn, dict) or not pn.get("file_path"):
            continue
        fp = str(pn["file_path"]).strip()
        pg = max(1, int(pn.get("page_number") or 1))
        key = (fp.lower(), pg)
        cur = existing_pn.get(key)
        c_ts = _parse_ts(pn.get("updated_at"))
        c_pinned = bool(pn.get("pinned", False))
        c_note = str(pn.get("note_text") or "").strip()
        if not c_pinned and not c_note:
            continue
        if not cur or (c_ts and c_ts > _parse_ts(cur.get("updated_at"))):
            db.upsert_page_note(
                file_path=fp,
                page_number=pg,
                pinned=c_pinned or (cur.get("pinned", False) if cur else False),
                note_text=c_note or (cur.get("note_text", "") if cur else ""),
                title=str(pn.get("title") or ""),
                breadcrumb=str(pn.get("breadcrumb") or ""),
                updated_at=c_ts or None,
            )

    # 6. Attendance (merge by subject_code; newer updated_at wins if manual or higher conducted)
    existing_att = {a["subject_code"]: a for a in db.get_all_attendance()}
    for att in (payload.get("attendance") or []):
        if not isinstance(att, dict) or not att.get("subject_code"):
            continue
        code = str(att["subject_code"]).strip()
        cur = existing_att.get(code)
        c_ts = _parse_ts(att.get("updated_at"))
        if not cur or (c_ts and c_ts > _parse_ts(cur.get("updated_at"))):
            db.upsert_attendance(
                subject_code=code,
                subject_name=str(att.get("subject_name") or code),
                attended=int(att.get("attended") or 0),
                conducted=int(att.get("conducted") or 0),
                target_percentage=float(att.get("target_percentage") or 75.0),
                semester=str(att.get("semester") or ""),
                source=str(att.get("source") or "manual"),
            )

    # 7. ISA & Grade Marks (merge by subject_code + semester; newer updated_at wins)
    existing_isa = {
        (m["subject_code"].strip().upper(), (m.get("semester") or "").strip().lower()): m
        for m in db.get_isa_marks()
    }
    for m in (payload.get("isa_marks") or []):
        if not isinstance(m, dict) or not m.get("subject_code"):
            continue
        code = str(m["subject_code"]).strip()
        sem = str(m.get("semester") or "").strip()
        cur = existing_isa.get((code.upper(), sem.lower()))
        c_ts = _parse_ts(m.get("updated_at"))
        if not cur or (c_ts and c_ts > _parse_ts(cur.get("updated_at"))):
            db.upsert_isa_marks(
                subject_code=code,
                subject_name=str(m.get("subject_name") or code),
                semester=sem,
                credits=float(m.get("credits") or 4.0),
                isa1_score=m.get("isa1_score"),
                isa1_max=float(m.get("isa1_max") or 40.0),
                isa1_weight=float(m.get("isa1_weight") or 20.0),
                isa2_score=m.get("isa2_score"),
                isa2_max=float(m.get("isa2_max") or 40.0),
                isa2_weight=float(m.get("isa2_weight") or 20.0),
                assignment_score=m.get("assignment_score"),
                assignment_max=float(m.get("assignment_max") or 10.0),
                assignment_weight=float(m.get("assignment_weight") or 10.0),
                project_or_lab=m.get("project_or_lab"),
                project_max=float(m.get("project_max") or 20.0),
                project_weight=float(m.get("project_weight") or 20.0),
                expected_esa=m.get("expected_esa"),
                esa_max=float(m.get("esa_max") or 100.0),
                esa_weight=float(m.get("esa_weight") or 50.0),
                total_max=float(m.get("total_max") or 0.0),
                is_cie=bool(m.get("is_cie")),
                source="manual",
            )

    # 8. Timetable (union entries by day_of_week + period_number + subject_name if missing)
    existing_tt = db.get_timetable()
    tt_keys = {
        (int(t["day_of_week"]), int(t["period_number"]), str(t.get("subject_name") or "").lower())
        for t in existing_tt
    }
    for t in (payload.get("timetable") or []):
        if not isinstance(t, dict) or not t.get("subject_name"):
            continue
        k = (int(t.get("day_of_week") or 0), int(t.get("period_number") or 1), str(t.get("subject_name")).lower())
        if k not in tt_keys:
            tt_keys.add(k)
            db.set_timetable_entry(
                day_of_week=k[0],
                period_number=k[1],
                subject_name=str(t.get("subject_name")).strip(),
                subject_code=str(t.get("subject_code") or "").strip(),
                start_time=str(t.get("start_time") or "").strip(),
                end_time=str(t.get("end_time") or "").strip(),
                room=str(t.get("room") or "").strip(),
                is_lab=bool(t.get("is_lab")),
            )

    # 9. Missed quiz/flashcard topics (union)
    server_missed = set(db.get_setting("study_missed_topics", []) or [])
    for topic in (payload.get("missed_topics") or []):
        if isinstance(topic, str) and topic.strip():
            server_missed.add(topic.strip())
    merged_missed = sorted(server_missed)
    db.set_setting("study_missed_topics", merged_missed)

    # 9b. Past semesters for cumulative CGPA (union/merge by semester name)
    existing_past = db.get_setting("cgpa_past_semesters", []) or []
    past_map: Dict[str, Dict[str, Any]] = {}
    for item in existing_past:
        if isinstance(item, dict) and str(item.get("semester") or "").strip():
            sem_k = str(item["semester"]).strip().lower()
            past_map[sem_k] = {
                "semester": str(item["semester"]).strip(),
                "credits": float(item.get("credits") or 0),
                "sgpa": float(item.get("sgpa") or 0),
            }
    for item in (payload.get("past_semesters") or []):
        if not isinstance(item, dict):
            continue
        sem_n = str(item.get("semester") or "").strip()
        if not sem_n:
            continue
        sem_k = sem_n.lower()
        if sem_k not in past_map:
            try:
                cr = float(item.get("credits") or 0)
                sg = float(item.get("sgpa") or 0)
                if cr > 0:
                    past_map[sem_k] = {"semester": sem_n, "credits": cr, "sgpa": sg}
            except (TypeError, ValueError):
                pass
    merged_past = sorted(past_map.values(), key=lambda x: x["semester"].lower())
    db.set_setting("cgpa_past_semesters", merged_past)

    # 10. AI Config keys/models/baseUrls merge (fill missing keys on either side)
    client_ai = payload.get("ai_config")
    raw_ai = ai_service._load_raw_config()
    if isinstance(client_ai, dict):
        changed_ai = False
        for prov, c_key in (client_ai.get("keys") or {}).items():
            if c_key and "••••" not in str(c_key) and not raw_ai["keys"].get(prov):
                raw_ai["keys"][prov] = str(c_key).strip()
                changed_ai = True
        for prov, c_url in (client_ai.get("base_urls") or {}).items():
            if c_url and not raw_ai["base_urls"].get(prov):
                raw_ai["base_urls"][prov] = str(c_url).strip()
                changed_ai = True
        for prov, c_model in (client_ai.get("models") or {}).items():
            if c_model and not raw_ai["models"].get(prov):
                raw_ai["models"][prov] = str(c_model).strip()
                changed_ai = True
        if changed_ai:
            db.set_setting("ai_config", raw_ai)

    # 11. Slide files diff
    server_pdfs = set(list_relative_pdf_paths(config.slides_dir))
    client_pdfs = {str(p).strip().lstrip("/") for p in (payload.get("client_slide_files") or []) if p}
    missing_on_client = sorted(server_pdfs - client_pdfs)
    missing_on_server = sorted(client_pdfs - server_pdfs)

    return {
        "ok": True,
        "synced_at": datetime.now(timezone.utc).isoformat(),
        "profile": db.get_profile(),
        "courses": courses_data,
        "attendance": db.get_all_attendance(),
        "isa_marks": db.get_isa_marks(),
        "timetable": db.get_timetable(),
        "assignments": db.get_assignments(),
        "bookmarks": db.get_bookmarks(),
        "recent": db.get_recent_files(),
        "page_notes": db.get_page_notes(),
        "missed_topics": merged_missed,
        "past_semesters": merged_past,
        "ai_config": raw_ai if payload.get("include_ai_keys", True) else ai_service.get_public_config(),
        "server_slide_files": sorted(server_pdfs),
        "missing_on_client": missing_on_client,
        "missing_on_server": missing_on_server,
    }

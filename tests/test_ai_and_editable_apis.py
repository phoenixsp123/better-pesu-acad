"""
Tests for editable academic endpoints and multi-provider AI Slides Assistant.
"""

import json
import tempfile
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest
from pypdf import PdfWriter

from backend.config import Config
from backend.app import create_app


def _make_pdf_with_text(path: Path, text: str) -> None:
    """Create a valid minimal PDF containing searchable text using raw PDF operators."""
    path.parent.mkdir(parents=True, exist_ok=True)
    # Build a valid single-page PDF with Helvetica text stream
    safe_text = text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
    stream_data = f"BT /F1 12 Tf 72 720 Td ({safe_text}) Tj ET".encode("latin-1", errors="ignore")
    objs = [
        b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
        b"2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n",
        b"3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>\nendobj\n",
        b"4 0 obj\n<< /Length " + str(len(stream_data)).encode() + b" >>\nstream\n" + stream_data + b"\nendstream\nendobj\n",
        b"5 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
    ]
    out = bytearray(b"%PDF-1.4\n")
    offsets = [0]
    for obj in objs:
        offsets.append(len(out))
        out.extend(obj)
    xref_pos = len(out)
    out.extend(f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode())
    for off in offsets[1:]:
        out.extend(f"{off:010d} 00000 n \n".encode())
    out.extend(f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode())
    path.write_bytes(bytes(out))


@pytest.fixture
def client_with_slides():
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp_path = Path(tmpdir)
        (tmp_path / "slides").mkdir(parents=True, exist_ok=True)
        (tmp_path / "slides" / ".keep").write_text("", encoding="utf-8")
        (tmp_path / "courses.json").write_text("{}", encoding="utf-8")
        cfg = Config(data_dir=tmp_path)
        pdf1 = cfg.slides_dir / "Sem-3" / "UE25CS242A - OS" / "Unit 1" / "01 - Deadlocks.pdf"
        pdf2 = cfg.slides_dir / "Sem-3" / "UE25CS252A - DSA" / "Unit 1" / "01 - AVL Trees.pdf"
        _make_pdf_with_text(pdf1, "Deadlock prevention requires breaking Coffman conditions like mutual exclusion and circular wait.")
        _make_pdf_with_text(pdf2, "AVL trees are self balancing binary search trees with balance factor between -1 and 1.")

        courses = {
            "Sem-3": {
                "UE25CS242A - OS": {
                    "id": "101",
                    "code": "UE25CS242A",
                    "title": "Operating System",
                    "units": {
                        "Unit 1": [{
                            "class_no": 1,
                            "title": "Deadlocks",
                            "files": [{
                                "name": "01 - Deadlocks.pdf",
                                "path": "Sem-3/UE25CS242A - OS/Unit 1/01 - Deadlocks.pdf",
                                "type": "pdf"
                            }]
                        }]
                    }
                },
                "UE25CS252A - DSA": {
                    "id": "102",
                    "code": "UE25CS252A",
                    "title": "Data Structures",
                    "units": {
                        "Unit 1": [{
                            "class_no": 1,
                            "title": "AVL Trees",
                            "files": [{
                                "name": "01 - AVL Trees.pdf",
                                "path": "Sem-3/UE25CS252A - DSA/Unit 1/01 - AVL Trees.pdf",
                                "type": "pdf"
                            }]
                        }]
                    }
                }
            }
        }
        cfg.courses_json.write_text(json.dumps(courses), encoding="utf-8")

        app = create_app(cfg)
        app.config["TESTING"] = True
        with app.test_client() as client:
            yield client, cfg


def test_editable_attendance_target_timetable_assignments_isa(client_with_slides):
    client, _ = client_with_slides

    # 1. Attendance target updates on manual edit
    client.post("/api/attendance", json={
        "subject_code": "UE25CS242A",
        "subject_name": "Operating System",
        "attended": 15,
        "conducted": 20,
        "target_percentage": 75
    })
    client.post("/api/attendance", json={
        "subject_code": "UE25CS242A",
        "subject_name": "Operating System",
        "attended": 18,
        "conducted": 22,
        "target_percentage": 85
    })
    recs = client.get("/api/attendance").get_json()["records"]
    assert recs[0]["target_percentage"] == 85.0
    assert recs[0]["attended"] == 18

    # 2. Timetable add -> update -> delete
    tt_add = client.post("/api/timetable", json={
        "day_of_week": 0,
        "period_number": 2,
        "subject_code": "UE25CS242A",
        "subject_name": "Operating System",
        "start_time": "09:40 AM",
        "end_time": "10:35 AM",
        "room": "MRD 301",
        "is_lab": False
    })
    assert tt_add.status_code == 201
    entry_id = tt_add.get_json()["id"]

    tt_upd = client.put(f"/api/timetable/{entry_id}", json={
        "day_of_week": 0,
        "period_number": 3,
        "subject_code": "UE25CS242A",
        "subject_name": "OS Lab",
        "start_time": "10:45 AM",
        "end_time": "12:30 PM",
        "room": "Lab 2",
        "is_lab": True
    })
    assert tt_upd.status_code == 200
    tt_list = client.get("/api/timetable?day=0").get_json()["timetable"]
    assert len(tt_list) == 1
    assert tt_list[0]["subject_name"] == "OS Lab"
    assert tt_list[0]["is_lab"] == 1

    assert client.delete(f"/api/timetable/{entry_id}").status_code == 200
    assert len(client.get("/api/timetable?day=0").get_json()["timetable"]) == 0

    # 3. Assignment edit
    asg_id = client.post("/api/assignments", json={
        "title": "Draft",
        "subject": "OS",
        "due_date": "2026-12-20",
        "priority": "low"
    }).get_json()["assignment"]["id"]
    upd_asg = client.put(f"/api/assignments/{asg_id}", json={
        "title": "Final OS Report",
        "subject": "Operating System",
        "due_date": "2026-12-22",
        "priority": "high",
        "notes": "Include scheduling charts"
    })
    assert upd_asg.status_code == 200
    items = client.get("/api/assignments").get_json()["assignments"]
    assert items[0]["title"] == "Final OS Report"
    assert items[0]["priority"] == "high"
    assert items[0]["notes"] == "Include scheduling charts"

    # 4. ISA Marks save with custom per-subject reduction weights, 5-credit lab section & credit inference
    from backend.db import infer_credits_from_code
    assert infer_credits_from_code("UE25CS243A") == 4.0
    assert infer_credits_from_code("UE25CS252A") == 5.0
    assert infer_credits_from_code("UZ25UZ221A") == 2.0

    isa_save = client.post("/api/grades/isa", json={
        "subject_code": "UE25CS252A",
        "subject_name": "Operating System",
        "semester": "Sem-3",
        "isa1_score": 40,
        "isa1_max": 40,
        "isa1_weight": 15,
        "isa2_score": 40,
        "isa2_max": 40,
        "isa2_weight": 15,
        "assignment_score": 10,
        "assignment_max": 10,
        "assignment_weight": 20,
        "project_or_lab": 20,
        "project_max": 20,
        "project_weight": 20,
        "expected_esa": 88,
        "esa_max": 100,
        "esa_weight": 50,
        "total_max": 120,
        "is_cie": False
    })
    assert isa_save.status_code == 200
    marks = client.get("/api/grades/isa?semester=Sem-3").get_json()["marks"]
    os_mark = next(m for m in marks if m["subject_code"] == "UE25CS252A")
    assert os_mark["credits"] == 5.0  # inferred from UE25CS252A
    assert os_mark["isa1_weight"] == 15.0
    assert os_mark["assignment_weight"] == 20.0
    assert os_mark["project_weight"] == 20.0
    assert os_mark["total_max"] == 120.0
    assert os_mark["cie_total"] == 70.0  # 15 + 15 + 20 + 20
    assert os_mark["expected_esa"] == 88.0
    assert client.delete("/api/grades/isa/UE25CS252A?semester=Sem-3").status_code == 200


def test_ai_config_per_provider_keys_and_masking(client_with_slides):
    client, _ = client_with_slides

    # Save Gemini key
    res1 = client.post("/api/ai/config", json={
        "provider": "gemini",
        "model": "gemini-2.5-flash",
        "api_key": "AIzaSyTestKey123456"
    })
    assert res1.status_code == 200
    cfg1 = res1.get_json()["config"]
    assert cfg1["provider"] == "gemini"
    assert cfg1["has_api_key"] is True
    assert "AIzaSyTestKey123456" not in json.dumps(cfg1)

    # Switch to Claude & save Claude key
    res2 = client.post("/api/ai/config", json={
        "provider": "claude",
        "model": "claude-sonnet-4-20250514",
        "api_key": "sk-ant-test-999999"
    })
    assert res2.status_code == 200
    cfg2 = res2.get_json()["config"]
    assert cfg2["provider"] == "claude"
    assert cfg2["configured_providers"]["gemini"] is True
    assert cfg2["configured_providers"]["claude"] is True

    # Ensure /api/settings redacts raw API keys
    all_settings = client.get("/api/settings").get_json()
    assert "AIzaSyTestKey123456" not in json.dumps(all_settings)
    assert "sk-ant-test-999999" not in json.dumps(all_settings)


def test_ai_indexing_and_multi_provider_ask(client_with_slides):
    client, _ = client_with_slides

    # Index slides
    idx_res = client.post("/api/ai/index", json={"force": True})
    assert idx_res.status_code == 200
    idx_data = idx_res.get_json()
    assert idx_data["files_indexed"] == 2
    assert idx_data["pages_with_text"] == 2

    def fake_post(url, headers=None, json=None, timeout=90):
        resp = MagicMock()
        resp.status_code = 200
        if "generativelanguage.googleapis.com" in url:
            resp.json.return_value = {
                "candidates": [{"content": {"parts": [{"text": "Gemini answer: Coffman conditions [01 - Deadlocks.pdf | Page 1].\n[[SLIDE_IMAGE: 01 - Deadlocks.pdf | page=1 | caption=Deadlock diagram]]"}]}}]
            }
        elif "api.anthropic.com" in url:
            resp.json.return_value = {
                "content": [{"type": "text", "text": "Claude answer: Mutual exclusion & circular wait."}]
            }
        else:
            resp.json.return_value = {
                "choices": [{"message": {"content": "OpenAI-compat answer: Balance factor in [-1, 1]."}}]
            }
        return resp

    with patch("backend.ai_assistant.requests.post", side_effect=fake_post) as mock_post:
        # Gemini ask
        client.post("/api/ai/config", json={"provider": "gemini", "model": "gemini-2.5-flash", "api_key": "AIzaTest1234"})
        r_gem = client.post("/api/ai/ask", json={"question": "What are Coffman conditions?", "scope": "all"})
        assert r_gem.status_code == 200
        d_gem = r_gem.get_json()
        assert "Gemini answer" in d_gem["answer"]
        assert "[[SLIDE_IMAGE" not in d_gem["answer"]
        assert len(d_gem.get("visuals", [])) == 1
        assert d_gem["visuals"][0]["kind"] == "slide"
        assert d_gem["visuals"][0]["page"] == 1
        assert d_gem["slides_searched"] == 2
        assert len(d_gem["sources"]) >= 1

        # Claude ask
        client.post("/api/ai/config", json={"provider": "claude", "model": "claude-sonnet-4-20250514", "api_key": "sk-ant-1234"})
        r_cld = client.post("/api/ai/ask", json={"question": "Explain deadlock", "scope": "subject", "semester": "Sem-3", "subject": "Operating System"})
        assert r_cld.status_code == 200
        assert "Claude answer" in r_cld.get_json()["answer"]

        # OpenAI / Custom ask
        client.post("/api/ai/config", json={"provider": "custom", "model": "llama-3.3-70b-versatile", "base_url": "https://api.groq.com/openai/v1", "api_key": "gsk_1234"})
        r_cus = client.post("/api/ai/ask", json={"question": "What is AVL balance factor?", "scope": "all"})
        assert r_cus.status_code == 200
        assert "OpenAI-compat answer" in r_cus.get_json()["answer"]
        assert mock_post.call_count == 3

    # Mobile sync bundle
    bundle = client.get("/api/mobile/sync-bundle")
    assert bundle.status_code == 200
    assert "courses" in bundle.get_json()


def test_ai_in_viewer_context_assignment_action_and_voice_transcribe(client_with_slides):
    client, _ = client_with_slides
    client.post("/api/ai/config", json={"provider": "gemini", "model": "gemini-2.5-flash", "api_key": "AIzaTest1234"})

    captured_payloads = []

    def fake_post(url, headers=None, json=None, files=None, data=None, timeout=90):
        resp = MagicMock()
        resp.status_code = 200
        if "generateContent" in url and json:
            captured_payloads.append(json)
            user_parts = json["contents"][-1]["parts"]
            has_audio = any((p.get("inline_data") or {}).get("mime_type", "").startswith("audio/") for p in user_parts)
            if has_audio:
                resp.json.return_value = {"candidates": [{"content": {"parts": [{"text": "Explain deadlock prevention from this slide"}]}}]}
            else:
                resp.json.return_value = {
                    "candidates": [{
                        "content": {
                            "parts": [{
                                "text": (
                                    "You are looking at Coffman deadlock prevention conditions. "
                                    "I also added your assignment.\n"
                                    "[[ADD_ASSIGNMENT: title=Deadlock Report | subject=Operating System | due_date=2026-12-25 | priority=high | notes=Cover Coffman conditions]]"
                                )
                            }]
                        }
                    }]
                }
        return resp

    with patch("backend.ai_assistant.SlideAIService.render_slide_page_png", return_value=b"\x89PNG\r\n\x1a\nfake"), \
         patch("backend.ai_assistant.requests.post", side_effect=fake_post):
        res = client.post(
            "/api/ai/ask",
            json={
                "question": "What's this thing I'm looking at? Also add an assignment for OS.",
                "scope": "file",
                "file_path": "Sem-3/UE25CS242A - OS/Unit 1/01 - Deadlocks.pdf",
                "current_page": 1,
            },
        )
        assert res.status_code == 200
        body = res.get_json()
        assert body["current_page"] == 1
        assert "[[ADD_ASSIGNMENT" not in body["answer"]
        assert len(body.get("actions", [])) == 1
        asg = body["actions"][0]["assignment"]
        assert asg["title"] == "Deadlock Report"
        assert asg["subject"] == "Operating System"
        assert asg["due_date"] == "2026-12-25"
        assert asg["priority"] == "high"

        # Verify system instruction highlighted CURRENTLY VIEWED SLIDE PAGE and attached image inline_data
        sys_txt = captured_payloads[0]["system_instruction"]["parts"][0]["text"]
        assert "[CURRENTLY VIEWED SLIDE PAGE:" in sys_txt
        last_parts = captured_payloads[0]["contents"][-1]["parts"]
        assert any((p.get("inline_data") or {}).get("mime_type") == "image/png" for p in last_parts)

        # Verify assignment was actually saved to planner DB
        asg_list = client.get("/api/assignments").get_json()["assignments"]
        assert any(a["title"] == "Deadlock Report" and a["due_date"] == "2026-12-25" for a in asg_list)

        # Verify voice audio transcription endpoint
        tr_res = client.post(
            "/api/ai/transcribe",
            json={"audio_b64": "AQIDBA==", "mime_type": "audio/webm"},
        )
        assert tr_res.status_code == 200
        tr_body = tr_res.get_json()
        assert tr_body["ok"] is True
        assert tr_body["text"] == "Explain deadlock prevention from this slide"


def test_page_notes_study_set_slide_only_visuals_and_two_way_sync(client_with_slides):
    client, cfg = client_with_slides
    client.post("/api/ai/config", json={"provider": "gemini", "model": "gemini-2.5-flash", "api_key": "AIzaTest1234"})

    # 1. Combined PDF with brackets inside filename should resolve [[SLIDE_IMAGE]] without tag leakage
    comb_rel = "Sem-3/UE25CS242A - OS/Unit 1/00 - [Combined] Unit 1.pdf"
    _make_pdf_with_text(cfg.slides_dir / comb_rel, "Paging translates virtual addresses to physical frames.")

    # 2. Save a pinned page + sticky note
    pn_res = client.post("/api/page-notes", json={
        "file_path": comb_rel,
        "page_number": 1,
        "pinned": True,
        "note_text": "Remember TLB hit ratio formula!",
        "title": "00 - [Combined] Unit 1.pdf",
    })
    assert pn_res.status_code == 200
    assert pn_res.get_json()["note"]["pinned"] is True
    all_notes = client.get("/api/page-notes").get_json()["notes"]
    assert len(all_notes) == 1
    assert all_notes[0]["note_text"] == "Remember TLB hit ratio formula!"

    seen_sys = []

    def fake_post(url, headers=None, json=None, timeout=90):
        resp = MagicMock()
        resp.status_code = 200
        sys_txt = json["system_instruction"]["parts"][0]["text"]
        seen_sys.append(sys_txt)
        user_txt = json["contents"][-1]["parts"][0]["text"]
        if "flashcards" in user_txt or "quiz" in user_txt or "study" in sys_txt.lower() and "JSON" in sys_txt:
            resp.json.return_value = {
                "candidates": [{
                    "content": {
                        "parts": [{
                            "text": '{"items": [{"id": 1, "type": "mcq", "topic": "Paging", "marks": 1, "question": "What does a page table map?", "options": ["Virtual to physical", "Disk to cache", "CPU to bus", "None"], "correct_index": 0, "answer": "Virtual to physical", "explanation": "Maps VPN to PFN.", "page": 1}]}'
                        }]
                    }
                }]
            }
        else:
            resp.json.return_value = {
                "candidates": [{
                    "content": {
                        "parts": [{
                            "text": (
                                "Paging uses page tables [00 - [Combined] Unit 1.pdf | Page 1].\n"
                                f"[[SLIDE_IMAGE: {comb_rel} | page=1 | caption=Paging slide]]\n"
                                "[[WEB_IMAGE: paging diagram | caption=Should be stripped]]\n"
                                "[[GENERATE_IMAGE: draw paging | caption=Should also be stripped]]"
                            )
                        }]
                    }
                }]
            }
        return resp

    with patch("backend.ai_assistant.requests.post", side_effect=fake_post):
        ask_res = client.post("/api/ai/ask", json={
            "question": "Explain paging and my TLB note",
            "scope": "file",
            "file_path": comb_rel,
            "current_page": 1,
        })
        assert ask_res.status_code == 200
        ask_data = ask_res.get_json()
        # Raw tags must NEVER leak, and web/generated images must NEVER be attached
        assert "[[" not in ask_data["answer"]
        assert len(ask_data["visuals"]) == 1
        assert ask_data["visuals"][0]["kind"] == "slide"
        assert "Remember TLB hit ratio formula!" in seen_sys[0]

        # 3. Study Set (Quiz & Flashcards) + Missed topics
        ss_res = client.post("/api/ai/study-set", json={
            "mode": "quiz",
            "question_type": "mcq",
            "scope": "file",
            "file_path": comb_rel,
            "count": 4,
        })
        assert ss_res.status_code == 200
        ss_data = ss_res.get_json()
        assert ss_data["mode"] == "quiz"
        assert len(ss_data["items"]) == 1
        assert ss_data["items"][0]["topic"] == "Paging"

    missed_res = client.post("/api/study-missed-topics", json={"add": ["Paging", "TLB"]})
    assert missed_res.status_code == 200
    assert "Paging" in missed_res.get_json()["topics"]

    # 4. Two-way Wi-Fi sync merges assignments/notes from BOTH laptop & phone
    client.post("/api/assignments", json={
        "title": "Laptop Task",
        "subject": "OS",
        "due_date": "2026-12-22",
    })
    sync_res = client.post("/api/mobile/two-way-sync", json={
        "assignments": [{
            "id": "phone-asg-1",
            "title": "Phone Task",
            "subject": "DSA",
            "due_date": "2026-12-23",
            "priority": "high",
            "status": "pending",
            "updated_at": "2026-12-18T06:00:00+00:00",
        }],
        "bookmarks": [{
            "file_path": "Sem-3/UE25CS252A - DSA/Unit 1/01 - AVL Trees.pdf",
            "title": "AVL Trees",
            "page_number": 3,
        }],
        "page_notes": [{
            "file_path": "Sem-3/UE25CS252A - DSA/Unit 1/01 - AVL Trees.pdf",
            "page_number": 2,
            "pinned": True,
            "note_text": "LL rotation case",
            "title": "AVL Trees",
            "updated_at": "2026-12-18T06:00:00+00:00",
        }],
        "missed_topics": ["AVL Rotations"],
        "client_slide_files": ["Sem-3/UE25CS252A - DSA/Unit 1/01 - AVL Trees.pdf"],
    })
    assert sync_res.status_code == 200
    merged = sync_res.get_json()
    assert merged["ok"] is True
    titles = {a["title"] for a in merged["assignments"]}
    assert {"Laptop Task", "Phone Task"}.issubset(titles)
    assert any(n["note_text"] == "Remember TLB hit ratio formula!" for n in merged["page_notes"])
    assert any(n["note_text"] == "LL rotation case" for n in merged["page_notes"])
    assert "AVL Rotations" in merged["missed_topics"]
    assert "Paging" in merged["missed_topics"]
    assert "Sem-3/UE25CS242A - OS/Unit 1/01 - Deadlocks.pdf" in merged["missing_on_client"]

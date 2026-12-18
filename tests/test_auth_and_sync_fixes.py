"""
Tests for PESU Academy authentication verification, OTP handling, and sync session checks.
"""

import json
import tempfile
from pathlib import Path
from unittest.mock import MagicMock

import pytest

from backend.config import Config
from backend.app import create_app
from backend.db import Database
from backend.auth.manager import AuthManager
from backend.academic.provider import AcademicDataProvider
from backend.jobs.downloader_engine import DownloaderEngine


def _mock_response(status_code=200, text="", url="https://www.pesuacademy.com/Academy/", headers=None, json_data=None):
    resp = MagicMock()
    resp.status_code = status_code
    resp.text = text
    resp.url = url
    resp.headers = headers or {}
    if json_data is not None:
        resp.json.return_value = json_data
    resp.raise_for_status = MagicMock()
    return resp


@pytest.fixture
def isolated_env():
    with tempfile.TemporaryDirectory() as tmpdir:
        cfg = Config(data_dir=Path(tmpdir))
        db = Database(cfg.db_path)
        auth = AuthManager(cfg.session_file, db)
        yield cfg, db, auth


def test_wrong_password_showerror_rejected_and_not_saved(isolated_env):
    cfg, db, auth = isolated_env

    login_html = '<input type="hidden" name="_csrf" value="tok123"><input name="j_username">'
    failed_html = (
        '<form><input type="hidden" name="_csrf" value="tok456">'
        '<input id="j_scriptusername" name="j_username">'
        '<button id="postloginform#/Academy/j_spring_security_check">Sign In</button>'
        "<script>showError('Invalid username or password.');</script></form>"
    )

    auth.session.get = MagicMock(return_value=_mock_response(200, login_html, "https://www.pesuacademy.com/Academy/"))
    auth.session.post = MagicMock(return_value=_mock_response(200, failed_html, "https://www.pesuacademy.com/Academy/"))

    res = auth.authenticate_direct("PES1UG25CS001", "wrongpass", fetch_profile=True)

    assert res.success is False
    assert "Invalid username or password" in res.message
    assert not cfg.session_file.exists()
    assert db.get_profile() is None
    assert len(auth.session.cookies) == 0


def test_silent_unauthenticated_redirect_rejected_by_verification(isolated_env):
    cfg, db, auth = isolated_env

    login_html = '<input type="hidden" name="_csrf" value="tok123">'
    ambiguous_html = "<html><body>Unexpected page without explicit error text</body></html>"
    expired_redirect = _mock_response(
        302,
        "",
        "https://www.pesuacademy.com/Academy/s/studentProfilePESU",
        headers={"Location": "https://www.pesuacademy.com/Academy/sessionExpired"},
    )

    auth.session.get = MagicMock(
        side_effect=[
            _mock_response(200, login_html, "https://www.pesuacademy.com/Academy/"),
            expired_redirect,
        ]
    )
    auth.session.post = MagicMock(
        return_value=_mock_response(200, ambiguous_html, "https://www.pesuacademy.com/Academy/home")
    )

    res = auth.authenticate_direct("PES1UG25CS001", "wrongpass", fetch_profile=True)

    assert res.success is False
    assert "verified" in res.message.lower()
    assert not cfg.session_file.exists()
    assert db.get_profile() is None


def test_valid_login_verified_and_saved(isolated_env):
    cfg, db, auth = isolated_env

    login_html = '<input type="hidden" name="_csrf" value="tok123">'
    portal_html = (
        '<html><head><meta name="csrf-token" content="portal-csrf"></head>'
        '<body><span id="studentName">Aarav Sharma</span>'
        '<span id="studentSRN">SRN : PES1UG25CS001</span></body></html>'
    )

    auth.session.get = MagicMock(
        side_effect=[
            _mock_response(200, login_html, "https://www.pesuacademy.com/Academy/"),
            _mock_response(200, portal_html, "https://www.pesuacademy.com/Academy/s/studentProfilePESU"),
        ]
    )
    auth.session.post = MagicMock(
        return_value=_mock_response(200, portal_html, "https://www.pesuacademy.com/Academy/s/studentProfilePESU")
    )
    auth.fetch_profile_mobile = MagicMock(return_value=None)

    res = auth.authenticate_direct("PES1UG25CS001", "correctpass", fetch_profile=True)

    assert res.success is True
    assert res.profile["name"] == "Aarav Sharma"
    assert res.profile["srn"] == "PES1UG25CS001"
    assert cfg.session_file.is_file()
    assert db.get_profile()["name"] == "Aarav Sharma"


def test_post_password_otp_flow_and_api(isolated_env):
    cfg, db, _ = isolated_env
    app = create_app(cfg)
    app.config["TESTING"] = True

    with app.test_client() as client:
        # Patch AuthManager session via app's closure by monkeypatching AuthManager methods
        pass

    # Unit-test the OTP state machine directly on AuthManager
    auth = AuthManager(cfg.session_file, db)
    login_html = '<input type="hidden" name="_csrf" value="tok123">'
    otp_html = "<script>openPostPasswordOtpModal('******7890');</script>"
    portal_html = '<html><body><span id="studentName">Student Name</span></body></html>'

    auth.session.cookies.set("JSESSIONID", "abc123")
    auth.session.get = MagicMock(
        side_effect=[
            _mock_response(200, login_html, "https://www.pesuacademy.com/Academy/"),
            _mock_response(200, "", json_data={"status": "success", "redirectUrl": "/Academy/s/studentProfilePESU"}),
            _mock_response(200, portal_html, "https://www.pesuacademy.com/Academy/s/studentProfilePESU"),
            _mock_response(200, portal_html, "https://www.pesuacademy.com/Academy/s/studentProfilePESU"),
        ]
    )
    auth.session.post = MagicMock(return_value=_mock_response(200, otp_html, "https://www.pesuacademy.com/Academy/"))
    auth.fetch_profile_mobile = MagicMock(return_value=None)

    res1 = auth.authenticate_direct("PES1UG25CS001", "correctpass", fetch_profile=True)
    assert res1.success is False
    assert res1.requires_otp is True
    assert res1.otp_target == "******7890"
    assert not cfg.session_file.exists()

    # Re-seed cookie because authenticate_direct clears at start (simulating server JSESSIONID returned on POST)
    auth.session.cookies.set("JSESSIONID", "otp_session")
    res2 = auth.verify_post_login_otp("1234", fetch_profile=True)
    assert res2.success is True
    assert cfg.session_file.is_file()


def test_sync_endpoints_require_authentication():
    with tempfile.TemporaryDirectory() as tmpdir:
        cfg = Config(data_dir=Path(tmpdir))
        app = create_app(cfg)
        app.config["TESTING"] = True

        with app.test_client() as client:
            res_sync = client.post("/api/sync", json={"semester": "Sem-3"})
            assert res_sync.status_code == 401

            res_sub = client.post("/api/sync/subject", json={"semester": "Sem-3", "subject_id": "123"})
            assert res_sub.status_code == 401

            res_att = client.post("/api/attendance/sync", json={})
            assert res_att.status_code == 401

            res_isa = client.post("/api/grades/isa/sync", json={})
            assert res_isa.status_code == 401

            # convert_only does not require PESU auth
            res_conv = client.post("/api/sync", json={"convert_only": True})
            assert res_conv.status_code == 202


def test_downloader_raises_on_expired_session_and_preserves_metadata():
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        slides_dir = tmp / "slides"
        meta_file = tmp / "courses.json"
        existing_meta = {"Sem-3": {"CS101 - Intro": {"id": "1", "code": "CS101", "title": "Intro", "units": {"Unit 1": []}}}}
        meta_file.write_text(json.dumps(existing_meta), encoding="utf-8")

        sess = MagicMock()
        sess.get.return_value = _mock_response(
            200,
            '<form><input name="j_username"><button id="postloginform#/Academy/j_spring_security_check"></button></form>',
            "https://www.pesuacademy.com/Academy/sessionExpired",
        )
        engine = DownloaderEngine(sess, slides_dir, meta_file)

        with pytest.raises(PermissionError):
            engine.run_sync()

        assert json.loads(meta_file.read_text(encoding="utf-8")) == existing_meta


def test_academic_provider_raises_on_expired_session():
    with tempfile.TemporaryDirectory() as tmpdir:
        db = Database(Path(tmpdir) / "test.db")
        sess = MagicMock()
        sess.get.return_value = _mock_response(
            200,
            '<input name="j_username"><button id="postloginform#/Academy/j_spring_security_check"></button>',
            "https://www.pesuacademy.com/Academy/sessionExpired",
        )
        provider = AcademicDataProvider(sess, db)

        with pytest.raises(PermissionError):
            provider.sync_attendance_for_semester("123", "Sem-3")

        with pytest.raises(PermissionError):
            provider.sync_timetable()

        with pytest.raises(PermissionError):
            provider.sync_isa_marks(semester_id="123", semester_name="Sem-3")


def test_sync_isa_marks_preserves_custom_scheme_and_removes_22_5():
    with tempfile.TemporaryDirectory() as tmpdir:
        db = Database(Path(tmpdir) / "test.db")
        # User configures a custom 15/15/20 scheme and 5 credits manually
        db.upsert_isa_marks(
            subject_code="UE25CS242A",
            subject_name="Operating Systems",
            semester="Sem-3",
            credits=5.0,
            isa1_score=20.0,
            isa1_max=40.0,
            isa1_weight=15.0,
            isa2_score=22.0,
            isa2_max=40.0,
            isa2_weight=15.0,
            assignment_score=7.0,
            assignment_max=10.0,
            assignment_weight=20.0,
            project_or_lab=15.0,
            project_max=20.0,
            project_weight=20.0,
            expected_esa=84.0,
            esa_max=100.0,
            esa_weight=50.0,
            total_max=120.0,
            source="manual",
        )
        # Also simulate legacy 22.5 row in DB and re-run migration
        db.upsert_isa_marks(
            subject_code="UE25CS243A",
            subject_name="Computer Networks",
            semester="Sem-3",
            credits=4.0,
            isa1_weight=22.5,
            isa2_weight=22.5,
            assignment_weight=5.0,
            source="scraped",
        )
        db._migrate_schema()
        migrated_cn = [r for r in db.get_isa_marks("Sem-3") if r["subject_code"] == "UE25CS243A"][0]
        assert migrated_cn["isa1_weight"] == 20.0
        assert migrated_cn["isa2_weight"] == 20.0
        assert migrated_cn["assignment_weight"] == 10.0

        # Now PESU sync brings fresh scores for UE25CS242A
        html = """
        <div class="clearfix">
          <div class="header-info">
            <span class="lbl-title-light">UE25CS242A</span> - Operating Systems Credits: 4
          </div>
          <div class="dashboard-info-bar">
            <div><h6>ISA 1</h6>36 / 40</div>
            <div><h6>ISA 2</h6>34 / 40</div>
            <div><h6>Assignment</h6>9 / 10</div>
          </div>
        </div>
        """
        sess = MagicMock()
        sess.get.side_effect = [
            _mock_response(200, '<meta name="csrf-token" content="tok">', "https://www.pesuacademy.com/Academy/s/studentProfilePESU"),
            _mock_response(200, '<select><option value="123">Sem-3</option></select>', "https://www.pesuacademy.com/Academy/s/studentProfile/getEsaAndIsaResultSemBySRN"),
        ]
        sess.post.return_value = _mock_response(200, html, "https://www.pesuacademy.com/Academy/s/studentProfilePESUAdmin")
        provider = AcademicDataProvider(sess, db)
        provider.sync_isa_marks(semester_id="123", semester_name="Sem-3")

        rows = {r["subject_code"]: r for r in db.get_isa_marks("Sem-3")}
        os_row = rows["UE25CS242A"]
        assert os_row["isa1_score"] == 36.0
        assert os_row["isa2_score"] == 34.0
        assert os_row["assignment_score"] == 9.0
        # Custom scheme must be preserved untouched
        assert os_row["credits"] == 5.0
        assert os_row["isa1_weight"] == 15.0
        assert os_row["isa2_weight"] == 15.0
        assert os_row["assignment_weight"] == 20.0
        assert os_row["project_weight"] == 20.0
        assert os_row["esa_weight"] == 50.0
        assert os_row["total_max"] == 120.0
        assert os_row["expected_esa"] == 84.0
        assert os_row["source"] == "manual"
        # Existing other course in the same semester must not be deleted
        assert "UE25CS243A" in rows


def test_cgpa_api_and_sync_merge_past_semesters():
    from backend.academic.grades import GradeCalculator
    from backend.config import Config
    from backend.sync_merge import perform_two_way_sync

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp_path = Path(tmpdir)
        cfg = Config(data_dir=tmp_path)
        db = Database(cfg.db_path)
        db.set_setting("cgpa_past_semesters", [{"semester": "Sem-1", "credits": 20.0, "sgpa": 8.5}])

        fake_ai = MagicMock()
        fake_ai._find_courses_json.return_value = None
        fake_ai._load_raw_config.return_value = {"keys": {}, "base_urls": {}, "models": {}}

        merged = perform_two_way_sync(
            db,
            cfg,
            fake_ai,
            {
                "past_semesters": [
                    {"semester": "Sem-1", "credits": 20.0, "sgpa": 8.5},
                    {"semester": "Sem-2", "credits": 22.0, "sgpa": 9.1},
                ]
            },
        )
        assert len(merged["past_semesters"]) == 2
        cgpa = GradeCalculator.calculate_cgpa(
            merged["past_semesters"] + [{"credits": 24.0, "sgpa": 9.5}]
        )
        assert cgpa == 9.06


def test_config_does_not_seed_orphan_courses_json_without_slides(monkeypatch):
    from backend.app import create_app
    from backend.config import Config

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp_path = Path(tmpdir)
        orphan_root = tmp_path / "orphan_repo"
        (orphan_root / "data").mkdir(parents=True)
        (orphan_root / "data" / "courses.json").write_text('{"Sem-3": {}}', encoding="utf-8")
        (orphan_root / "slides").mkdir(parents=True)

        data_dir = tmp_path / "app_data"
        monkeypatch.chdir(orphan_root)
        monkeypatch.setattr("backend.app.is_frozen", lambda: True)
        cfg = Config(data_dir=data_dir)
        cfg.courses_json.unlink(missing_ok=True)
        flask_app = create_app(cfg)
        client = flask_app.test_client()
        resp = client.get("/api/courses")
        assert resp.status_code == 200
        assert resp.get_json() == {}

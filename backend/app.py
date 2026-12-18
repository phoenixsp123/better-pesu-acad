"""
Main Flask application server for Better PESU Acad.
Binds to localhost, protects endpoints with origin & token checks,
and serves academic APIs and slides files safely.
"""

from __future__ import annotations

import base64
import json
import logging
import os
import re
import secrets
import socket
import time
from pathlib import Path
from urllib.parse import urlsplit
from typing import Optional

from flask import (
    Flask,
    jsonify,
    render_template,
    send_from_directory,
    request,
    Response,
    abort
)

from backend.config import Config, find_libreoffice, is_frozen
from backend.db import Database, infer_credits_from_code
from backend.auth.manager import AuthManager
from backend.academic.attendance import (
    AttendanceCalculator,
    export_attendance_to_csv,
    parse_attendance_csv
)
from backend.academic.planner import AcademicPlanner
from backend.academic.grades import GradeCalculator, SubjectGrade
from backend.academic.provider import AcademicDataProvider
from backend.ai_assistant import SlideAIService
from backend.jobs.sync_manager import SyncManager
from backend.sync_merge import list_relative_pdf_paths, perform_two_way_sync

logger = logging.getLogger("betterpesu.app")


def get_lan_ips() -> list[str]:
    ips: list[str] = []
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        primary = s.getsockname()[0]
        s.close()
        if primary and not primary.startswith("127."):
            ips.append(primary)
    except Exception:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip and not ip.startswith("127.") and ip not in ips:
                ips.append(ip)
    except Exception:
        pass
    return ips


def start_lan_discovery_responder(app: Flask, discovery_port: int = 49152) -> None:
    """Start a tiny background UDP responder so mobile apps on the same Wi-Fi auto-find this Mac."""
    import threading

    def _serve():
        try:
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(("0.0.0.0", discovery_port))
        except Exception as e:
            logger.debug("LAN discovery socket unavailable (%s)", e)
            return
        while True:
            try:
                data, addr = sock.recvfrom(512)
                if b"BETTERPESU_DISCOVER" in data:
                    port = int(app.config.get("BETTERPESU_PORT", 5055))
                    ips = get_lan_ips()
                    primary = ips[0] if ips else "127.0.0.1"
                    reply = json.dumps({
                        "app": "betterpesu",
                        "port": port,
                        "url": f"http://{primary}:{port}",
                        "urls": [f"http://{ip}:{port}" for ip in ips],
                        "host": socket.gethostname(),
                    }).encode("utf-8")
                    sock.sendto(reply, addr)
            except Exception:
                continue

    t = threading.Thread(target=_serve, daemon=True, name="BetterPESU-Landiscovery")
    t.start()


def create_app(config: Optional[Config] = None, allow_lan: bool = False, server_port: int = 5055) -> Flask:
    if config is None:
        config = Config()

    app = Flask(
        __name__,
        template_folder=str(config.templates_dir),
        static_folder=str(config.static_dir)
    )

    # Security: internal app token generated per session
    app_token = secrets.token_hex(16)
    app.config["BETTERPESU_TOKEN"] = app_token
    app.config["BETTERPESU_CONFIG"] = config
    app.config["BETTERPESU_ALLOW_LAN"] = allow_lan
    app.config["BETTERPESU_PORT"] = server_port
    app.config["SEND_FILE_MAX_AGE_DEFAULT"] = 3600

    # Initialize services
    db = Database(config.db_path)
    auth_mgr = AuthManager(config.session_file, db)
    sync_mgr = SyncManager(config, auth_mgr)
    planner = AcademicPlanner(db)
    academic_provider = AcademicDataProvider(auth_mgr.session, db)
    ai_service = SlideAIService(config, db)

    # Lightweight in-memory caches to prevent repetitive NTFS/SQLite/network stalls on Windows
    wifi_sync_cache = {"enabled": bool(db.get_setting("wifi_sync_enabled", True))}
    cached_lo_path = find_libreoffice()
    courses_cache: dict = {"key": None, "data": None}
    sem_remote_cache: dict = {"ts": 0.0, "map": {}}

    def _read_courses_cached() -> dict:
        target_file = None
        candidates = [config.courses_json]
        if not is_frozen():
            candidates.extend([
                Path.cwd() / "data" / "courses.json",
                Path.cwd() / "pesu-notes" / "data" / "courses.json",
                Path(__file__).resolve().parent.parent / "data" / "courses.json",
                Path(__file__).resolve().parent.parent / "pesu-notes" / "data" / "courses.json",
            ])
        for c in candidates:
            if c.is_file() and c.stat().st_size > 0:
                target_file = c
                break
        if not target_file:
            return {}
        stat = target_file.stat()
        key = (str(target_file), stat.st_mtime_ns, stat.st_size)
        if courses_cache["key"] == key and courses_cache["data"] is not None:
            return courses_cache["data"]
        with open(target_file, "r", encoding="utf-8") as f:
            data = json.load(f)
        courses_cache["key"] = key
        courses_cache["data"] = data
        return data

    def is_local_request() -> bool:
        """Validate local origin fast without opening SQLite on every localhost static/API request."""
        if allow_lan:
            return True
        if request.remote_addr in ("127.0.0.1", "::1", "localhost"):
            host = request.host.split(":")[0].strip("[]").lower()
            if host not in ("localhost", "127.0.0.1", "::1"):
                return False
            origin = request.headers.get("Origin")
            if origin:
                parsed = urlsplit(origin)
                if parsed.scheme not in ("http", "https") or parsed.netloc != request.host:
                    return False
            return True
        path = request.path or ""
        is_mobile_sync_route = path.startswith("/api/mobile/") or path.startswith("/files/")
        if is_mobile_sync_route and wifi_sync_cache["enabled"] and not request.headers.get("Origin"):
            return True
        return False

    @app.before_request
    def check_origin():
        if not is_local_request():
            return jsonify({"error": "Forbidden: Local access only."}), 403

    # --- UI Rendering ---
    @app.get("/")
    def index():
        return render_template("index.html", app_token=app_token)

    # --- System & Status ---
    @app.get("/api/system/status")
    def system_status():
        return jsonify({
            "app_name": "Better PESU Acad",
            "version": "2.0.0",
            "libreoffice_available": cached_lo_path is not None,
            "libreoffice_path": cached_lo_path,
            "data_directory": str(config.data_dir),
            "slides_directory": str(config.slides_dir),
            "db_path": str(config.db_path),
            "token": app_token
        })

    # --- Authentication Endpoints ---
    @app.get("/api/auth/status")
    def auth_status():
        is_valid = auth_mgr.is_session_valid()
        profile = db.get_profile()
        return jsonify({
            "authenticated": is_valid,
            "profile": profile,
            "has_saved_session": config.session_file.is_file()
        })

    @app.post("/api/auth/login")
    def auth_login():
        payload = request.get_json(silent=True) or {}
        username = (payload.get("username") or "").strip()
        password = payload.get("password") or ""
        if not username or not password.strip():
            return jsonify({"error": "Username and password are required."}), 400

        res = auth_mgr.authenticate_direct(username, password, fetch_profile=True)
        if res.requires_otp:
            return jsonify({
                "requires_otp": True,
                "otp_target": res.otp_target or "",
                "message": res.message
            }), 202
        if not res.success:
            return jsonify({"error": res.message}), 401

        # Also trigger background timetable/attendance sync if possible
        try:
            academic_provider.sync_timetable()
        except Exception:
            pass

        return jsonify({
            "message": res.message,
            "profile": res.profile
        })

    @app.post("/api/auth/verify-otp")
    def auth_verify_otp():
        payload = request.get_json(silent=True) or {}
        otp = (payload.get("otp") or "").strip()
        if not otp:
            return jsonify({"error": "OTP is required.", "requires_otp": True}), 400

        res = auth_mgr.verify_post_login_otp(otp, fetch_profile=True)
        if not res.success:
            status = 400 if res.requires_otp else 401
            return jsonify({"error": res.message, "requires_otp": res.requires_otp}), status

        try:
            academic_provider.sync_timetable()
        except Exception:
            pass

        return jsonify({
            "message": res.message,
            "profile": res.profile
        })

    @app.post("/api/auth/resend-otp")
    def auth_resend_otp():
        data = auth_mgr.resend_post_login_otp()
        if data.get("status") != "success":
            return jsonify({"error": data.get("message") or "Unable to resend OTP."}), 400
        return jsonify(data)

    @app.post("/api/auth/logout")
    def auth_logout():
        auth_mgr.clear_session()
        return jsonify({"message": "Successfully logged out and cleared session."})

    @app.get("/api/auth/profile")
    def get_profile():
        prof = db.get_profile()
        return jsonify(prof or {})

    @app.post("/api/auth/profile")
    def update_profile():
        data = request.get_json(silent=True) or {}
        prof = db.get_profile() or {
            "name": "",
            "srn": "",
            "prn": "",
            "branch": "",
            "semester": "",
            "section": "",
            "campus": "",
            "email": "",
            "auth_provider": "local"
        }
        for k in ["name", "srn", "prn", "branch", "semester", "section", "campus", "email"]:
            if k in data and data[k] is not None:
                prof[k] = str(data[k]).strip()
        db.save_profile(prof)
        return jsonify({"message": "Profile updated successfully.", "profile": db.get_profile()})

    # --- Courses & Slides Endpoints ---
    @app.get("/api/courses")
    def courses():
        try:
            return jsonify(_read_courses_cached())
        except Exception as e:
            logger.error("Could not read courses.json: %s", e)
            return jsonify({"error": "Could not read courses catalog."}), 500

    @app.get("/api/semesters")
    def list_semesters():
        try:
            fast_only = request.args.get("fast") in ("1", "true", "yes")
            local_data = _read_courses_cached()
            local_sems = list(local_data.keys()) if isinstance(local_data, dict) else []

            pesu_map = dict(sem_remote_cache["map"]) if (time.monotonic() - sem_remote_cache["ts"]) < 300.0 else {}
            if not fast_only and not pesu_map and auth_mgr.is_session_valid():
                try:
                    downloader = sync_mgr.downloader
                    pesu_map = downloader.get_semesters()
                    sem_remote_cache["map"] = dict(pesu_map)
                    sem_remote_cache["ts"] = time.monotonic()
                except Exception as e:
                    logger.warning("Could not fetch semesters from PESU: %s", e)

            pesu_sems = list(pesu_map.keys())
            all_sems = sorted(list(set(local_sems + pesu_sems)))
            return jsonify({
                "semesters": all_sems,
                "details": [{"name": s, "id": pesu_map.get(s, "")} for s in all_sems]
            })
        except Exception as e:
            return jsonify({"error": str(e)}), 500

    # --- Safe File Serving & Desktop System Integrations ---
    def resolve_slide_file(raw_path: str) -> Optional[Path]:
        if not raw_path:
            return None
        clean = raw_path.strip().lstrip("/").replace("\\", "/")
        if clean.lower().startswith("slides/"):
            clean = clean[7:]
        target = config.slides_dir / clean
        if target.is_file():
            return target
        candidates = [
            Path.cwd() / "slides" / clean,
            Path.cwd() / "pesu-notes" / "slides" / clean,
            Path(__file__).resolve().parent.parent / "slides" / clean,
            Path(__file__).resolve().parent.parent / "pesu-notes" / "slides" / clean,
        ]
        for cand in candidates:
            if cand.is_file():
                return cand
        return None

    @app.get("/files/<path:filename>")
    def serve_file(filename: str):
        target = resolve_slide_file(filename)
        if not target:
            return jsonify({"error": "File not found"}), 404
        return send_from_directory(
            target.parent,
            target.name,
            as_attachment=False,
            conditional=True,
            max_age=3600,
        )

    @app.get("/files/download/<path:filename>")
    def download_file(filename: str):
        target = resolve_slide_file(filename)
        if not target:
            return jsonify({"error": "File not found"}), 404
        return send_from_directory(target.parent, target.name, as_attachment=True, download_name=target.name)

    @app.get("/api/files/pages")
    def get_pdf_page_count():
        raw_path = request.args.get("path", "")
        target = resolve_slide_file(raw_path)
        if not target or not target.is_file():
            return jsonify({"error": "File not found"}), 404
        try:
            with open(target, "rb") as f:
                data = f.read()
            matches = len(re.findall(rb'/Type\s*/Page\b[^s]', data))
            if matches == 0:
                count_match = re.search(rb'/Type\s*/Pages.*?/Count\s+(\d+)', data, re.DOTALL)
                if count_match:
                    matches = int(count_match.group(1))
            return jsonify({"path": raw_path, "pages": max(1, matches)})
        except Exception as e:
            logger.warning("Could not count PDF pages for %s: %s", raw_path, e)
            return jsonify({"path": raw_path, "pages": 1})

    @app.post("/api/slides/merge-units")
    def merge_units():
        from backend.jobs.pdf_merger import merge_all_units, update_courses_json_with_combined
        res = merge_all_units(config.slides_dir)
        update_courses_json_with_combined(config.courses_json, config.slides_dir)
        return jsonify({
            "message": f"Successfully processed {res['units_processed']} units and generated/updated {res['units_merged']} combined PDFs.",
            "units_processed": res["units_processed"],
            "units_merged": res["units_merged"]
        })

    @app.post("/api/files/open-native")
    def open_file_native():
        import subprocess, sys
        payload = request.get_json(silent=True) or {}
        raw_path = payload.get("path") or ""
        target = resolve_slide_file(raw_path)
        if not target:
            return jsonify({"error": "File not found on disk"}), 404
        try:
            if sys.platform == "darwin":
                subprocess.Popen(["open", str(target)])
            elif sys.platform == "win32":
                os.startfile(str(target))
            else:
                subprocess.Popen(["xdg-open", str(target)])
            return jsonify({"success": True, "message": f"Opened {target.name} in default viewer."})
        except Exception as e:
            logger.warning("Could not open native viewer: %s", e)
            return jsonify({"error": str(e)}), 500

    @app.post("/api/files/reveal-in-finder")
    def reveal_in_finder():
        import subprocess, sys
        payload = request.get_json(silent=True) or {}
        raw_path = payload.get("path") or ""
        target = resolve_slide_file(raw_path)
        if not target:
            return jsonify({"error": "File not found on disk"}), 404
        try:
            if sys.platform == "darwin":
                subprocess.Popen(["open", "-R", str(target)])
            elif sys.platform == "win32":
                subprocess.Popen(["explorer", f"/select,{target}"])
            else:
                subprocess.Popen(["xdg-open", str(target.parent)])
            return jsonify({"success": True, "message": f"Revealed {target.name} in file manager."})
        except Exception as e:
            logger.warning("Could not reveal file in finder: %s", e)
            return jsonify({"error": str(e)}), 500

    # --- Synchronization Endpoints ---
    @app.post("/api/sync")
    def start_sync():
        payload = request.get_json(silent=True) or {}
        semester = payload.get("semester")
        convert_only = payload.get("convert_only", False)

        if not convert_only and not auth_mgr.is_session_valid():
            return jsonify({"error": "You must be signed in to PESU Academy to sync materials."}), 401

        selection = None
        if semester:
            selection = {"semester": semester}

        try:
            state = sync_mgr.start_sync(selection=selection, convert_only=convert_only)
            return jsonify(state), 202
        except RuntimeError as e:
            return jsonify({"error": str(e)}), 409
        except Exception as e:
            return jsonify({"error": str(e)}), 500

    @app.post("/api/sync/subject")
    def sync_subject():
        payload = request.get_json(silent=True) or {}
        semester = payload.get("semester")
        subject_id = payload.get("subject_id")

        if not semester or not subject_id:
            return jsonify({"error": "Semester and subject_id are required."}), 400

        if not auth_mgr.is_session_valid():
            return jsonify({"error": "You must be signed in to PESU Academy to sync materials."}), 401

        selection = {"semester": str(semester), "subject_id": str(subject_id)}
        try:
            state = sync_mgr.start_sync(selection=selection)
            return jsonify(state), 202
        except RuntimeError as e:
            return jsonify({"error": str(e)}), 409
        except Exception as e:
            return jsonify({"error": str(e)}), 500

    @app.get("/api/sync/status")
    def sync_status():
        return jsonify(sync_mgr.get_status())

    @app.post("/api/sync/cancel")
    def sync_cancel():
        cancelled = sync_mgr.cancel()
        return jsonify({"cancelled": cancelled})

    # --- Attendance Endpoints ---
    @app.get("/api/attendance")
    def get_attendance():
        sem = request.args.get("semester")
        records = db.get_all_attendance(semester=sem)
        analyses = []
        for r in records:
            analysis = AttendanceCalculator.analyze_subject(
                subject_code=r["subject_code"],
                subject_name=r["subject_name"],
                attended=r["attended"],
                conducted=r["conducted"],
                target_percentage=r.get("target_percentage", 75.0)
            )
            data = analysis.to_dict()
            data["updated_at"] = r.get("updated_at")
            data["source"] = r.get("source")
            data["semester"] = r.get("semester", "")
            analyses.append(data)
        return jsonify({"records": analyses, "semester": sem})

    @app.post("/api/attendance")
    def upsert_attendance():
        payload = request.get_json(silent=True) or {}
        code = payload.get("subject_code", "").strip()
        name = payload.get("subject_name", "").strip() or code
        attended = int(payload.get("attended", 0))
        conducted = int(payload.get("conducted", 0))
        target = float(payload.get("target_percentage", 75.0))

        if not code:
            return jsonify({"error": "Subject code is required."}), 400
        if conducted < attended:
            conducted = attended

        db.upsert_attendance(
            subject_code=code,
            subject_name=name,
            attended=attended,
            conducted=conducted,
            target_percentage=target,
            semester=payload.get("semester", ""),
            source="manual"
        )
        return jsonify({"message": "Attendance saved successfully."}), 201

    @app.put("/api/attendance/<subject_code>/target")
    def set_target(subject_code: str):
        payload = request.get_json(silent=True) or {}
        target = float(payload.get("target_percentage", 75.0))
        db.set_attendance_target(subject_code, target)
        return jsonify({"message": f"Target updated to {target}%."})

    @app.delete("/api/attendance/<subject_code>")
    def delete_attendance(subject_code: str):
        db.delete_attendance(subject_code)
        return jsonify({"message": "Subject attendance removed."})

    @app.post("/api/attendance/simulate")
    def simulate_attendance():
        payload = request.get_json(silent=True) or {}
        attended = int(payload.get("attended", 0))
        conducted = int(payload.get("conducted", 0))
        target = float(payload.get("target_percentage", 75.0))
        bunk_count = int(payload.get("bunk_count", 0))
        attend_count = int(payload.get("attend_count", 0))
        chain = payload.get("chain", [])

        if chain:
            results = AttendanceCalculator.simulate_custom_chain(attended, conducted, chain)
            return jsonify({"type": "chain", "results": results})

        new_att = attended + attend_count
        new_cond = conducted + attend_count + bunk_count
        analysis = AttendanceCalculator.analyze_subject(
            subject_code="SIM",
            subject_name="Simulated Scenario",
            attended=new_att,
            conducted=new_cond,
            target_percentage=target
        )
        matrix = AttendanceCalculator.generate_bunk_matrix(new_att, new_cond, max_miss=5)
        return jsonify({
            "analysis": analysis.to_dict(),
            "bunk_matrix": matrix
        })

    @app.get("/api/attendance/export")
    def export_csv():
        records = db.get_all_attendance()
        analyses = [
            AttendanceCalculator.analyze_subject(
                r["subject_code"],
                r["subject_name"],
                r["attended"],
                r["conducted"],
                r.get("target_percentage", 75.0)
            ) for r in records
        ]
        csv_text = export_attendance_to_csv(analyses)
        return Response(
            csv_text,
            mimetype="text/csv",
            headers={"Content-Disposition": "attachment;filename=attendance.csv"}
        )

    @app.post("/api/attendance/import")
    def import_csv():
        if "file" in request.files:
            content = request.files["file"].read().decode("utf-8", errors="ignore")
        else:
            payload = request.get_json(silent=True) or {}
            content = payload.get("csv_content", "")

        records = parse_attendance_csv(content)
        if not records:
            return jsonify({"error": "No valid attendance records found in CSV."}), 400

        for r in records:
            db.upsert_attendance(
                subject_code=r["subject_code"],
                subject_name=r["subject_name"],
                attended=r["attended"],
                conducted=r["conducted"],
                target_percentage=r.get("target_percentage", 75.0),
                source="csv_import"
            )
        return jsonify({"message": f"Successfully imported {len(records)} subjects."}), 201

    @app.post("/api/attendance/sync")
    def sync_live_attendance():
        if not auth_mgr.is_session_valid():
            return jsonify({"error": "You must be signed in to PESU Academy to sync attendance."}), 401

        payload = request.get_json(silent=True) or {}
        semester_id = payload.get("semester_id")
        semester_name = payload.get("semester", "")

        try:
            sems = {}
            try:
                sems = sync_mgr.downloader.get_semesters()
            except PermissionError:
                raise
            except Exception as e:
                logger.warning("Could not fetch semesters for attendance sync: %s", e)

            if semester_name and not semester_id and semester_name in sems:
                semester_id = sems[semester_name]

            if not semester_id:
                if not sems:
                    return jsonify({"error": "No semesters found on PESU Academy profile."}), 400
                semester_name, semester_id = list(sems.items())[-1]

            records = academic_provider.sync_attendance_for_semester(str(semester_id), semester_name=semester_name)
            return jsonify({
                "message": f"Synced attendance for {len(records)} subjects ({semester_name or semester_id}).",
                "records": records,
                "semester": semester_name
            })
        except PermissionError as e:
            return jsonify({"error": str(e)}), 401
        except Exception as e:
            logger.exception("Failed to sync attendance: %s", e)
            return jsonify({"error": f"Failed to sync attendance: {str(e)}"}), 500

    # --- Timetable Endpoints ---
    @app.get("/api/timetable")
    def get_timetable():
        day = request.args.get("day", type=int)
        entries = db.get_timetable(day_of_week=day)
        return jsonify({"timetable": entries})

    @app.post("/api/timetable/sync")
    def sync_timetable():
        if not auth_mgr.is_session_valid():
            return jsonify({"error": "You must be signed in to PESU Academy to sync timetable."}), 401
        try:
            entries = academic_provider.sync_timetable()
            return jsonify({
                "message": f"Synced {len(entries)} timetable periods from PESU Academy.",
                "timetable": entries
            })
        except PermissionError as e:
            return jsonify({"error": str(e)}), 401
        except Exception as e:
            logger.exception("Failed to sync timetable: %s", e)
            return jsonify({"error": f"Failed to sync timetable: {str(e)}"}), 500

    @app.post("/api/timetable")
    def add_timetable_entry():
        p = request.get_json(silent=True) or {}
        day = int(p.get("day_of_week", 0))
        period = int(p.get("period_number", 1))
        name = p.get("subject_name", "").strip()
        code = p.get("subject_code", "").strip()
        start = p.get("start_time", "").strip()
        end = p.get("end_time", "").strip()
        room = p.get("room", "").strip()
        is_lab = bool(p.get("is_lab", False))

        if not name:
            return jsonify({"error": "Subject name is required."}), 400

        entry_id = db.set_timetable_entry(day, period, name, code, start, end, room, is_lab)
        return jsonify({"id": entry_id, "message": "Timetable entry added."}), 201

    @app.put("/api/timetable/<int:entry_id>")
    def update_timetable_entry(entry_id: int):
        p = request.get_json(silent=True) or {}
        day = int(p.get("day_of_week", 0))
        period = int(p.get("period_number", 1))
        name = p.get("subject_name", "").strip()
        code = p.get("subject_code", "").strip()
        start = p.get("start_time", "").strip()
        end = p.get("end_time", "").strip()
        room = p.get("room", "").strip()
        is_lab = bool(p.get("is_lab", False))

        if not name:
            return jsonify({"error": "Subject name is required."}), 400

        ok = db.update_timetable_entry(entry_id, day, period, name, code, start, end, room, is_lab)
        if not ok:
            return jsonify({"error": "Timetable entry not found."}), 404
        return jsonify({"id": entry_id, "message": "Timetable entry updated."})

    @app.delete("/api/timetable/<int:entry_id>")
    def delete_timetable_entry(entry_id: int):
        ok = db.delete_timetable_entry(entry_id)
        if not ok:
            return jsonify({"error": "Timetable entry not found."}), 404
        return jsonify({"message": "Timetable entry deleted."})

    @app.delete("/api/timetable")
    def clear_timetable():
        day = request.args.get("day", type=int)
        db.clear_timetable(day_of_week=day)
        return jsonify({"message": "Timetable cleared."})

    # --- Assignments Endpoints ---
    @app.get("/api/assignments")
    def get_assignments():
        subj = request.args.get("subject")
        return jsonify({"assignments": planner.list_assignments(subject_filter=subj)})

    @app.post("/api/assignments")
    def add_assignment():
        p = request.get_json(silent=True) or {}
        title = p.get("title", "").strip()
        subject = p.get("subject", "").strip()
        due_date = p.get("due_date", "").strip()
        priority = p.get("priority", "medium")
        notes = p.get("notes", "").strip()

        if not title or not subject or not due_date:
            return jsonify({"error": "Title, subject, and due date are required."}), 400

        item = planner.create_assignment(title, subject, due_date, priority, notes)
        return jsonify({"message": "Assignment created.", "assignment": item}), 201

    @app.put("/api/assignments/<assignment_id>")
    def update_assignment(assignment_id: str):
        p = request.get_json(silent=True) or {}
        title = p.get("title", "").strip()
        subject = p.get("subject", "").strip()
        due_date = p.get("due_date", "").strip()
        priority = p.get("priority", "medium")
        status = p.get("status")
        notes = p.get("notes", "").strip()

        if not title or not subject or not due_date:
            return jsonify({"error": "Title, subject, and due date are required."}), 400

        ok = planner.update_assignment(assignment_id, title, subject, due_date, priority, status, notes)
        if not ok:
            return jsonify({"error": "Assignment not found."}), 404
        return jsonify({"message": "Assignment updated."})

    @app.put("/api/assignments/<assignment_id>/toggle")
    def toggle_assignment(assignment_id: str):
        p = request.get_json(silent=True) or {}
        completed = bool(p.get("completed", False))
        planner.toggle_assignment(assignment_id, completed)
        return jsonify({"message": "Assignment updated."})

    @app.delete("/api/assignments/<assignment_id>")
    def delete_assignment(assignment_id: str):
        planner.remove_assignment(assignment_id)
        return jsonify({"message": "Assignment removed."})

    # --- Grades, ISA Results & GPA Predictor ---
    @app.get("/api/grades/isa")
    def get_isa_marks():
        sem = request.args.get("semester")
        marks = db.get_isa_marks(semester=sem)
        if not marks and auth_mgr.is_session_valid():
            try:
                marks = academic_provider.sync_isa_marks(semester_name=sem or "")
            except Exception as e:
                logger.warning("Auto sync ISA marks on get: %s", e)
        if not marks:
            # Seed with attendance subjects if none exist
            att = db.get_all_attendance(semester=sem)
            for a in att:
                code_u = (a["subject_code"] or "").upper()
                name_u = (a.get("subject_name") or "").upper()
                is_cie = code_u.startswith("UZ") or bool(re.search(r"\bCIE\b", code_u) or re.search(r"\bCIE\b", name_u) or "INNOVATION" in name_u)
                default_isa_max = 45.0 if is_cie else 40.0
                inferred_cr = infer_credits_from_code(code_u, fallback=4.0)
                db.upsert_isa_marks(
                    subject_code=a["subject_code"],
                    subject_name=a["subject_name"],
                    semester=sem or a.get("semester", ""),
                    credits=inferred_cr,
                    isa1_max=default_isa_max,
                    isa2_max=default_isa_max,
                    project_max=20.0 if abs(inferred_cr - 5.0) < 0.01 else 10.0,
                    source="attendance_seed"
                )
            marks = db.get_isa_marks(semester=sem)

        for m in marks:
            code_u = (m.get("subject_code") or "").upper()
            name_u = (m.get("subject_name") or "").upper()
            is_cie = bool(m.get("is_cie")) or code_u.startswith("UZ") or bool(re.search(r"\bCIE\b", code_u) or re.search(r"\bCIE\b", name_u) or "INNOVATION" in name_u) or m.get("isa1_max") == 45.0
            m["is_cie"] = is_cie
            if m.get("source") != "manual":
                m["credits"] = infer_credits_from_code(code_u, fallback=m.get("credits") or 4.0)
            if not m.get("esa_max") or m.get("esa_max") <= 0:
                m["esa_max"] = 50.0 if is_cie else 100.0
            if m.get("isa1_weight") is None or abs(float(m["isa1_weight"]) - 22.5) < 0.01:
                if (
                    m.get("isa1_weight") is not None
                    and abs(float(m["isa1_weight"]) - 22.5) < 0.01
                    and abs(float(m.get("isa2_weight") or 0) - 22.5) < 0.01
                    and abs(float(m.get("assignment_weight") or 0) - 5.0) < 0.01
                ):
                    m["assignment_weight"] = 10.0
                m["isa1_weight"] = 20.0
            if m.get("isa2_weight") is None or abs(float(m["isa2_weight"]) - 22.5) < 0.01:
                m["isa2_weight"] = 20.0
            if m.get("assignment_weight") is None:
                m["assignment_weight"] = 10.0
            if not m.get("project_max") or m.get("project_max") <= 0:
                m["project_max"] = 20.0
            if m.get("project_weight") is None:
                m["project_weight"] = 20.0
            if m.get("esa_weight") is None:
                m["esa_weight"] = 50.0
            if is_cie:
                if not m.get("isa1_max") or m.get("isa1_max") == 40.0:
                    m["isa1_max"] = 45.0
                if not m.get("isa2_max") or m.get("isa2_max") == 40.0:
                    m["isa2_max"] = 45.0

        return jsonify({"marks": marks, "semester": sem})

    @app.post("/api/grades/isa")
    def upsert_isa_mark():
        p = request.get_json(silent=True) or {}
        code = (p.get("subject_code") or "").strip()
        name = (p.get("subject_name") or "").strip() or code or "Course"
        if not code:
            code = re.sub(r"[^A-Za-z0-9]+", "", name.upper())[:12] or "COURSE"

        def _opt_float(val):
            if val is None or str(val).strip() == "":
                return None
            return float(val)

        isa1_max = float(p.get("isa1_max", 40.0) or 40.0)
        isa1_weight = float(p.get("isa1_weight", 20.0) if p.get("isa1_weight") is not None else 20.0)
        isa2_max = float(p.get("isa2_max", isa1_max) or isa1_max)
        isa2_weight = float(p.get("isa2_weight", 20.0) if p.get("isa2_weight") is not None else 20.0)
        asg_max = float(p.get("assignment_max", 10.0) or 10.0)
        asg_weight = float(p.get("assignment_weight", 10.0) if p.get("assignment_weight") is not None else 10.0)
        lab_max = float(p.get("project_max", 20.0) or 20.0)
        lab_weight = float(p.get("project_weight", 20.0) if p.get("project_weight") is not None else 20.0)
        raw_cr = p.get("credits")
        credits = float(raw_cr) if raw_cr is not None else infer_credits_from_code(code, fallback=4.0)
        isa1_score = _opt_float(p.get("isa1_score"))
        isa2_score = _opt_float(p.get("isa2_score"))
        asg_score = _opt_float(p.get("assignment_score"))
        lab_score = _opt_float(p.get("project_or_lab"))
        expected_esa = _opt_float(p.get("expected_esa"))
        is_cie = bool(p.get("is_cie", False))
        esa_max = float(p.get("esa_max", 50.0 if is_cie else 100.0) or (50.0 if is_cie else 100.0))
        esa_weight = float(p.get("esa_weight", 50.0) if p.get("esa_weight") is not None else 50.0)
        total_max = _opt_float(p.get("total_max"))
        semester = (p.get("semester") or "").strip()
        target_grade = (p.get("target_grade") or "S").strip().upper()

        db.upsert_isa_marks(
            subject_code=code,
            subject_name=name,
            semester=semester,
            credits=credits,
            isa1_score=isa1_score,
            isa1_max=isa1_max,
            isa1_weight=isa1_weight,
            isa2_score=isa2_score,
            isa2_max=isa2_max,
            isa2_weight=isa2_weight,
            assignment_score=asg_score,
            assignment_max=asg_max,
            assignment_weight=asg_weight,
            project_or_lab=lab_score,
            project_max=lab_max,
            project_weight=lab_weight,
            expected_esa=expected_esa,
            esa_max=esa_max,
            esa_weight=esa_weight,
            total_max=total_max,
            target_grade=target_grade,
            is_cie=is_cie,
            source="manual"
        )
        return jsonify({"message": "Course marks saved.", "subject_code": code})

    @app.delete("/api/grades/isa/<subject_code>")
    def delete_isa_mark(subject_code: str):
        sem = request.args.get("semester")
        db.delete_isa_marks(subject_code, semester=sem)
        return jsonify({"message": "Course removed from GPA predictor."})

    @app.post("/api/grades/isa/sync")
    def sync_isa_marks():
        if not auth_mgr.is_session_valid():
            return jsonify({"error": "You must be signed in to PESU Academy to fetch ISA marks."}), 401
        payload = request.get_json(silent=True) or {}
        sem_id = payload.get("semester_id")
        sem_name = payload.get("semester", "")
        try:
            records = academic_provider.sync_isa_marks(semester_id=sem_id, semester_name=sem_name)
            return jsonify({
                "message": f"Fetched ISA marks for {len(records)} subjects ({sem_name or 'current'}).",
                "marks": records,
                "semester": sem_name
            })
        except PermissionError as e:
            return jsonify({"error": str(e)}), 401
        except Exception as e:
            logger.exception("Failed to fetch ISA marks: %s", e)
            return jsonify({"error": f"Failed to fetch ISA marks: {str(e)}"}), 500

    @app.post("/api/grades/predict")
    def predict_gpa():
        payload = request.get_json(silent=True) or {}
        subjects = payload.get("subjects", [])
        results = []
        total_cred = 0.0
        weighted_points = 0.0

        for s in subjects:
            code = s.get("subject_code", "")
            name = s.get("subject_name", code)
            cred = float(s.get("credits", 4.0))
            cie = float(s.get("cie_total", s.get("cie", 0.0)))
            expected_esa = s.get("expected_esa")
            if expected_esa is not None and str(expected_esa).strip() != "":
                try:
                    expected_esa = float(expected_esa)
                except ValueError:
                    expected_esa = None
            else:
                expected_esa = None

            target_grade = (s.get("target_grade") or "S").upper()
            cutoffs = {"S": 90, "A": 80, "B": 70, "C": 60, "D": 50, "E": 40}
            target_cutoff = cutoffs.get(target_grade, 90)

            code_u = code.upper().strip()
            name_u = name.upper().strip()
            is_cie = code_u.startswith("UZ") or bool(re.search(r"\bCIE\b", code_u) or re.search(r"\bCIE\b", name_u) or "INNOVATION" in name_u) or float(s.get("isa1_max", 40.0)) == 45.0
            
            # ESA Max is 50 for CIE, 100 for regular subjects
            esa_max = 50.0 if is_cie else float(s.get("esa_max", 100.0))
            pts_needed_50 = max(0.0, float(target_cutoff - cie))

            if esa_max == 50.0:
                needed_esa = pts_needed_50
                is_impossible = (needed_esa > 50.0)
                actual_esa = expected_esa if expected_esa is not None else (needed_esa if not is_impossible else 0.0)
                actual_esa = min(50.0, max(0.0, actual_esa))
                pred_total = min(100.0, max(0.0, cie + actual_esa))
            else:
                # Regular course: ESA exam is 100 marks (50% weightage towards total of 100)
                needed_esa = pts_needed_50 * 2.0
                is_impossible = (needed_esa > 100.0)
                actual_esa = expected_esa if expected_esa is not None else (needed_esa if not is_impossible else 0.0)
                actual_esa = min(100.0, max(0.0, actual_esa))
                pred_total = min(100.0, max(0.0, cie + (actual_esa * 0.5)))

            if pred_total >= 90:
                grade_letter = "S"
                grade_point = 10.0
            elif pred_total >= 80:
                grade_letter = "A"
                grade_point = 9.0
            elif pred_total >= 70:
                grade_letter = "B"
                grade_point = 8.0
            elif pred_total >= 60:
                grade_letter = "C"
                grade_point = 7.0
            elif pred_total >= 50:
                grade_letter = "D"
                grade_point = 6.0
            elif pred_total >= 40:
                grade_letter = "E"
                grade_point = 5.0
            else:
                grade_letter = "F"
                grade_point = 0.0

            total_cred += cred
            weighted_points += (cred * grade_point)

            results.append({
                "subject_code": code,
                "subject_name": name,
                "credits": cred,
                "cie": round(cie, 2),
                "is_cie": is_cie,
                "esa_max": esa_max,
                "target_grade": target_grade,
                "target_esa_needed": round(needed_esa, 1),
                "is_impossible": is_impossible,
                "expected_esa": expected_esa,
                "predicted_total": round(pred_total, 1),
                "predicted_grade": grade_letter,
                "predicted_grade_point": grade_point
            })

        predicted_sgpa = round(weighted_points / total_cred, 2) if total_cred > 0 else 0.0
        return jsonify({
            "predicted_sgpa": predicted_sgpa,
            "total_credits": total_cred,
            "subjects": results,
            "results": results,
        })

    def _sanitize_past_semesters(raw_list):
        cleaned = []
        seen = {}
        for item in (raw_list or []):
            if not isinstance(item, dict):
                continue
            sem = str(item.get("semester") or "").strip()
            if not sem:
                continue
            try:
                cr = round(max(0.5, min(60.0, float(item.get("credits") or 0))), 2)
                sg = round(max(0.0, min(10.0, float(item.get("sgpa") or 0))), 2)
            except (TypeError, ValueError):
                continue
            key = sem.lower()
            entry = {"semester": sem, "credits": cr, "sgpa": sg}
            if key in seen:
                cleaned[seen[key]] = entry
            else:
                seen[key] = len(cleaned)
                cleaned.append(entry)
        return cleaned

    @app.get("/api/grades/cgpa")
    def get_cgpa_data():
        past = _sanitize_past_semesters(db.get_setting("cgpa_past_semesters", []) or [])
        return jsonify({"past_semesters": past})

    @app.post("/api/grades/cgpa")
    def save_cgpa_data():
        payload = request.get_json(silent=True) or {}
        past = _sanitize_past_semesters(payload.get("past_semesters", []))
        db.set_setting("cgpa_past_semesters", past)
        cgpa = GradeCalculator.calculate_cgpa(past)
        return jsonify({"past_semesters": past, "past_cgpa": cgpa})

    @app.post("/api/grades/calculate")
    def calculate_sgpa():
        p = request.get_json(silent=True) or {}
        raw_subjects = p.get("subjects", [])
        subjects = [
            SubjectGrade(
                subject_code=s.get("code", f"SUBJ-{i}"),
                subject_title=s.get("title", ""),
                credits=float(s.get("credits", 4.0)),
                grade=s.get("grade"),
                grade_point=float(s["grade_point"]) if s.get("grade_point") is not None else None,
                is_hypothetical=s.get("is_hypothetical", True)
            ) for i, s in enumerate(raw_subjects)
        ]
        sgpa = GradeCalculator.calculate_sgpa(subjects)
        return jsonify({"sgpa": sgpa, "subjects": [s.to_dict() for s in subjects]})

    @app.post("/api/grades/internals")
    def calculate_cie():
        p = request.get_json(silent=True) or {}
        isa1 = float(p.get("isa1", 0.0))
        isa2 = float(p.get("isa2", 0.0))
        asg = float(p.get("assignment", 0.0))
        lab = float(p.get("project_or_lab", 0.0))
        max_marks = float(p.get("max_marks", 50.0))

        result = GradeCalculator.calculate_cie_internals(isa1, isa2, asg, lab, max_marks)
        return jsonify(result)

    # --- Study Sessions ---
    @app.post("/api/study/session")
    def log_study_session():
        p = request.get_json(silent=True) or {}
        mode = p.get("mode", "focus")
        duration = int(p.get("duration_seconds", 1500))
        subject = p.get("subject")
        notes = p.get("notes", "")

        sess_id = db.record_study_session(mode, duration, subject, notes)
        return jsonify({"id": sess_id, "message": "Study session recorded."}), 201

    # --- Bookmarks & Recent ---
    @app.get("/api/bookmarks")
    def get_bookmarks():
        return jsonify({"bookmarks": db.get_bookmarks()})

    @app.post("/api/bookmarks")
    def toggle_bookmark():
        p = request.get_json(silent=True) or {}
        path = p.get("file_path", "").strip()
        title = p.get("title", "").strip()
        page = int(p.get("page_number", 1))
        notes = p.get("notes", "")
        crumb = p.get("breadcrumb", "")
        action = p.get("action")

        if not path:
            return jsonify({"error": "file_path is required."}), 400

        is_saved = db.is_bookmarked(path)
        if action == "remove" or (action is None and is_saved):
            db.remove_bookmark(path)
            return jsonify({"bookmarked": False, "message": "Bookmark removed."})
        else:
            db.add_bookmark(path, title or Path(path).name, page, notes, crumb)
            return jsonify({"bookmarked": True, "message": "Bookmark saved."})

    # --- Per-Page Slide Pins & Sticky Notes ---
    @app.get("/api/page-notes")
    def get_page_notes():
        file_path = request.args.get("file_path")
        pinned_only = request.args.get("pinned_only", "").lower() in ("1", "true", "yes")
        return jsonify({"notes": db.get_page_notes(file_path=file_path, pinned_only=pinned_only)})

    @app.post("/api/page-notes")
    def save_page_note():
        p = request.get_json(silent=True) or {}
        file_path = (p.get("file_path") or "").strip()
        if not file_path:
            return jsonify({"error": "file_path is required."}), 400
        page_number = max(1, int(p.get("page_number", 1) or 1))
        note = db.upsert_page_note(
            file_path=file_path,
            page_number=page_number,
            pinned=bool(p.get("pinned", False)),
            note_text=p.get("note_text") or "",
            title=p.get("title") or Path(file_path).name,
            breadcrumb=p.get("breadcrumb") or "",
        )
        return jsonify({"note": note})

    @app.delete("/api/page-notes")
    def delete_page_note():
        p = request.get_json(silent=True) or {}
        file_path = (p.get("file_path") or "").strip()
        page_number = max(1, int(p.get("page_number", 1) or 1))
        if not file_path:
            return jsonify({"error": "file_path is required."}), 400
        db.delete_page_note(file_path, page_number)
        return jsonify({"ok": True})

    @app.get("/api/recent")
    def get_recent():
        return jsonify({"recent": db.get_recent_files()})

    @app.post("/api/recent")
    def record_recent():
        p = request.get_json(silent=True) or {}
        path = p.get("file_path", "").strip()
        title = p.get("title", "").strip()
        crumb = p.get("breadcrumb", "")
        last_page = int(p.get("last_page", 1))

        if path:
            db.record_recent_file(path, title or Path(path).name, crumb, last_page)
        return jsonify({"message": "Recent document recorded."})

    @app.delete("/api/recent")
    def remove_recent():
        p = request.get_json(silent=True) or {}
        path = p.get("file_path", "").strip()
        if path:
            db.remove_recent_file(path)
        return jsonify({"message": "Recent document removed."})

    # --- App State & Settings ---
    @app.get("/api/state")
    def get_app_state():
        state = db.get_setting("app_state", {})
        return jsonify(state if isinstance(state, dict) else {})

    @app.post("/api/state")
    def save_app_state():
        p = request.get_json(silent=True) or {}
        current = db.get_setting("app_state", {})
        if not isinstance(current, dict):
            current = {}
        current.update(p)
        db.set_setting("app_state", current)
        return jsonify({"message": "State saved.", "state": current})

    # --- AI Slides Assistant & Provider Settings ---
    @app.get("/api/ai/config")
    def get_ai_config():
        return jsonify(ai_service.get_public_config())

    @app.post("/api/ai/config")
    def save_ai_config():
        p = request.get_json(silent=True) or {}
        try:
            updated = ai_service.save_config(p)
            return jsonify({"message": "AI settings saved.", "config": updated})
        except ValueError as e:
            return jsonify({"error": str(e)}), 400

    @app.post("/api/ai/test")
    def test_ai_connection():
        p = request.get_json(silent=True) or {}
        try:
            result = ai_service.test_connection(overrides=p if p else None)
            return jsonify(result)
        except PermissionError as e:
            return jsonify({"ok": False, "error": str(e)}), 401
        except ValueError as e:
            return jsonify({"ok": False, "error": str(e)}), 400
        except Exception as e:
            return jsonify({"ok": False, "error": str(e)}), 502

    @app.post("/api/ai/models")
    def list_ai_models():
        p = request.get_json(silent=True) or {}
        try:
            models = ai_service.list_available_models(overrides=p if p else None)
            return jsonify({"ok": True, "provider": p.get("provider", ""), "models": models})
        except PermissionError as e:
            return jsonify({"ok": False, "error": str(e)}), 401
        except ValueError as e:
            return jsonify({"ok": False, "error": str(e)}), 400
        except Exception as e:
            return jsonify({"ok": False, "error": str(e)}), 502

    @app.get("/api/ai/slide-image")
    def get_ai_slide_image():
        rel_path = (request.args.get("path") or "").strip()
        page_num = request.args.get("page", default=1, type=int) or 1
        if not rel_path:
            return jsonify({"error": "Missing path."}), 400
        png_bytes = ai_service.render_slide_page_png(rel_path, page_num)
        if not png_bytes:
            return jsonify({"error": "Could not render slide page image."}), 404
        return Response(png_bytes, mimetype="image/png")

    @app.get("/api/ai/media/generated/<filename>")
    def get_ai_generated_media(filename: str):
        safe_name = Path(filename).name
        if not safe_name or safe_name != filename:
            return jsonify({"error": "Invalid filename."}), 400
        target = ai_service._media_dir("generated") / safe_name
        if not target.is_file():
            return jsonify({"error": "Generated image not found."}), 404
        return Response(target.read_bytes(), mimetype="image/png")

    @app.get("/api/ai/index-stats")
    def get_ai_index_stats():
        return jsonify(ai_service.get_index_stats())

    @app.post("/api/ai/index")
    def build_ai_index():
        p = request.get_json(silent=True) or {}
        force = bool(p.get("force", False))
        try:
            stats = ai_service.index_all_slides(force_refresh=force)
            return jsonify({"message": "Slide index updated.", **stats})
        except Exception as e:
            logger.exception("Failed to index slides: %s", e)
            return jsonify({"error": str(e)}), 500

    @app.post("/api/ai/ask")
    def ask_ai_slides():
        p = request.get_json(silent=True) or {}
        try:
            result = ai_service.ask_slides(
                question=p.get("question", ""),
                scope=p.get("scope", "all"),
                semester=p.get("semester", ""),
                subject=p.get("subject", ""),
                unit=p.get("unit", ""),
                file_path=p.get("file_path", ""),
                current_page=p.get("current_page"),
                history=p.get("history") or [],
                overrides=p.get("overrides"),
            )
            return jsonify(result)
        except PermissionError as e:
            return jsonify({"error": str(e)}), 401
        except ValueError as e:
            return jsonify({"error": str(e)}), 400
        except Exception as e:
            logger.exception("AI slide Q&A error: %s", e)
            return jsonify({"error": str(e)}), 502

    @app.post("/api/ai/transcribe")
    def transcribe_ai_audio():
        p = request.get_json(silent=True) or {}
        try:
            text = ai_service.transcribe_audio(
                audio_b64=p.get("audio_b64", ""),
                mime_type=p.get("mime_type", "audio/webm"),
                overrides=p.get("overrides"),
            )
            return jsonify({"ok": True, "text": text})
        except PermissionError as e:
            return jsonify({"ok": False, "error": str(e)}), 401
        except ValueError as e:
            return jsonify({"ok": False, "error": str(e)}), 400
        except Exception as e:
            logger.exception("AI audio transcription error: %s", e)
            return jsonify({"ok": False, "error": str(e)}), 502

    @app.post("/api/ai/study-set")
    def generate_ai_study_set():
        p = request.get_json(silent=True) or {}
        try:
            result = ai_service.generate_study_set(
                mode=p.get("mode", "flashcards"),
                question_type=p.get("question_type", "mixed"),
                scope=p.get("scope", "all"),
                semester=p.get("semester", ""),
                subject=p.get("subject", ""),
                unit=p.get("unit", ""),
                file_path=p.get("file_path", ""),
                current_page=p.get("current_page"),
                count=p.get("count", 8),
                focus_topics=p.get("focus_topics") or [],
                overrides=p.get("overrides"),
            )
            return jsonify(result)
        except PermissionError as e:
            return jsonify({"error": str(e)}), 401
        except ValueError as e:
            return jsonify({"error": str(e)}), 400
        except Exception as e:
            logger.exception("Study set generation error: %s", e)
            return jsonify({"error": str(e)}), 502

    @app.get("/api/study-missed-topics")
    def get_study_missed_topics():
        return jsonify({"topics": db.get_setting("study_missed_topics", []) or []})

    @app.post("/api/study-missed-topics")
    def save_study_missed_topics():
        p = request.get_json(silent=True) or {}
        if "topics" in p and isinstance(p["topics"], list):
            cleaned = sorted({str(t).strip() for t in p["topics"] if str(t).strip()})
        else:
            current = set(db.get_setting("study_missed_topics", []) or [])
            for t in (p.get("add") or []):
                if str(t).strip():
                    current.add(str(t).strip())
            for t in (p.get("remove") or []):
                current.discard(str(t).strip())
            cleaned = sorted(current)
        db.set_setting("study_missed_topics", cleaned)
        return jsonify({"topics": cleaned})

    @app.get("/api/mobile/sync-info")
    def mobile_sync_info():
        port = app.config.get("BETTERPESU_PORT", 5055)
        ips = get_lan_ips()
        urls = [f"http://{ip}:{port}" for ip in ips]
        return jsonify({
            "ok": True,
            "wifi_sync_enabled": bool(db.get_setting("wifi_sync_enabled", True)),
            "port": port,
            "lan_ips": ips,
            "urls": urls,
            "primary_url": urls[0] if urls else f"http://127.0.0.1:{port}",
            "counts": {
                "slides": len(list_relative_pdf_paths(config.slides_dir)),
                "assignments": len(db.get_assignments()),
                "page_notes": len(db.get_page_notes()),
                "bookmarks": len(db.get_bookmarks()),
                "isa_marks": len(db.get_isa_marks()),
            },
        })

    @app.get("/api/mobile/sync-bundle")
    def mobile_sync_bundle():
        """Export current courses catalog & local DB state for mobile app companion sync."""
        courses_data = {}
        c_file = ai_service._find_courses_json()
        if c_file:
            try:
                with open(c_file, "r", encoding="utf-8") as f:
                    courses_data = json.load(f)
            except Exception:
                pass
        return jsonify({
            "profile": db.get_profile(),
            "courses": courses_data,
            "attendance": db.get_all_attendance(),
            "isa_marks": db.get_isa_marks(),
            "timetable": db.get_timetable(),
            "assignments": db.get_assignments(),
            "bookmarks": db.get_bookmarks(),
            "recent": db.get_recent_files(),
            "page_notes": db.get_page_notes(),
            "missed_topics": db.get_setting("study_missed_topics", []) or [],
            "server_slide_files": list_relative_pdf_paths(config.slides_dir),
        })

    @app.post("/api/mobile/two-way-sync")
    def mobile_two_way_sync():
        """Two-way merge between mobile device state and Mac server DB + courses tree."""
        p = request.get_json(silent=True) or {}
        try:
            merged = perform_two_way_sync(db, config, ai_service, p)
            return jsonify(merged)
        except Exception as e:
            logger.exception("Two-way sync error: %s", e)
            return jsonify({"ok": False, "error": str(e)}), 500

    @app.post("/api/mobile/upload-slide")
    def mobile_upload_slide():
        """Accept a PDF slide from mobile device that the Mac does not have yet."""
        p = request.get_json(silent=True) or {}
        rel_path = (p.get("rel_path") or "").strip().lstrip("/").replace("\\", "/")
        if rel_path.lower().startswith("slides/"):
            rel_path = rel_path[7:]
        data_b64 = (p.get("data_b64") or "").strip()
        if not rel_path or not data_b64 or not rel_path.lower().endswith(".pdf"):
            return jsonify({"ok": False, "error": "Invalid PDF upload payload."}), 400
        try:
            base_dir = config.slides_dir.resolve()
            dest = (base_dir / rel_path).resolve()
            if base_dir not in dest.parents:
                return jsonify({"ok": False, "error": "Access denied."}), 403
            raw_bytes = base64.b64decode(data_b64)
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(raw_bytes)
            return jsonify({"ok": True, "rel_path": rel_path, "bytes": len(raw_bytes)})
        except Exception as e:
            return jsonify({"ok": False, "error": str(e)}), 400

    # --- Settings & Migration ---
    @app.get("/api/settings")
    def get_settings():
        all_settings = db.get_all_settings()
        if "ai_config" in all_settings:
            all_settings["ai_config"] = ai_service.get_public_config()
        return jsonify(all_settings)

    @app.post("/api/settings")
    def save_settings():
        p = request.get_json(silent=True) or {}
        for k, v in p.items():
            db.set_setting(k, v)
            if k == "wifi_sync_enabled":
                wifi_sync_cache["enabled"] = bool(v)
        return jsonify({"message": "Settings saved."})

    @app.post("/api/migrate/localstorage")
    def migrate_localstorage():
        """
        Accept exported data from legacy browser localStorage and import into SQLite.
        """
        p = request.get_json(silent=True) or {}
        imported_asgs = 0
        imported_bms = 0
        imported_sessions = 0

        # Assignments
        for a in p.get("assignments", []):
            if a.get("title") and a.get("date"):
                db.save_assignment(
                    assignment_id=a.get("id") or str(uuid.uuid4()),
                    title=a["title"],
                    subject=a.get("subject", "General"),
                    due_date=a["date"],
                    status="completed" if a.get("done") else "pending"
                )
                imported_asgs += 1

        # Bookmarks
        for bm_path in p.get("bookmarks", []):
            if isinstance(bm_path, str) and bm_path:
                db.add_bookmark(bm_path, Path(bm_path).name)
                imported_bms += 1

        # Timer completed count
        sessions_count = int(p.get("sessions", 0))
        if sessions_count > 0:
            for _ in range(sessions_count):
                db.record_study_session("focus", 1500, notes="Migrated from localStorage")
                imported_sessions += 1

        return jsonify({
            "message": "Migration completed successfully.",
            "assignments_imported": imported_asgs,
            "bookmarks_imported": imported_bms,
            "sessions_imported": imported_sessions
        })

    return app


if __name__ == "__main__":
    app = create_app()
    app.run(host="127.0.0.1", port=5000, debug=True)

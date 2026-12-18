"""
SQLite database layer for Better PESU Acad.
Stores attendance snapshots, student profile, assignments, bookmarks,
recent documents, study sessions, timetable, and settings locally.
"""

from __future__ import annotations

import sqlite3
import json
import re
import logging
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

logger = logging.getLogger("betterpesu.db")

_COURSE_CREDITS_RE = re.compile(r"^[A-Z]{2,}\d{2}[A-Z]{2,4}(\d)(\d)(\d)[A-Z]*$")


def infer_credits_from_code(subject_code: str, fallback: float = 4.0) -> float:
    """Infer PESU course credits from the middle digit of the 3-digit course number (e.g. UE25CS243A -> 4)."""
    clean = re.sub(r"[^A-Za-z0-9]", "", (subject_code or "").upper())
    m = _COURSE_CREDITS_RE.match(clean) or re.search(r"(\d)(\d)(\d)[A-Z]?$", clean)
    if m:
        cr = int(m.group(2))
        if 1 <= cr <= 6:
            return float(cr)
    return float(fallback)


class Database:
    def __init__(self, db_path: Path | str):
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._init_schema()
        self._migrate_schema()

    def get_connection(self) -> sqlite3.Connection:
        conn = sqlite3.connect(str(self.db_path), timeout=30.0)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA busy_timeout = 30000")
        conn.execute("PRAGMA temp_store = MEMORY")
        conn.execute("PRAGMA cache_size = -16000")
        conn.execute("PRAGMA foreign_keys = ON")
        return conn

    def _init_schema(self) -> None:
        with self.get_connection() as conn:
            conn.execute("PRAGMA journal_mode = WAL")
            conn.execute("PRAGMA synchronous = NORMAL")
            cursor = conn.cursor()
            cursor.executescript("""
                CREATE TABLE IF NOT EXISTS student_profile (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    name TEXT,
                    srn TEXT,
                    prn TEXT,
                    branch TEXT,
                    semester TEXT,
                    section TEXT,
                    campus TEXT,
                    email TEXT,
                    avatar_url TEXT,
                    auth_provider TEXT DEFAULT 'credentials',
                    updated_at TEXT
                );

                CREATE TABLE IF NOT EXISTS attendance (
                    subject_code TEXT PRIMARY KEY,
                    subject_name TEXT NOT NULL,
                    semester TEXT DEFAULT '',
                    attended INTEGER NOT NULL DEFAULT 0,
                    conducted INTEGER NOT NULL DEFAULT 0,
                    percentage REAL NOT NULL DEFAULT 0.0,
                    target_percentage REAL NOT NULL DEFAULT 75.0,
                    source TEXT DEFAULT 'scraped',
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS attendance_history (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    subject_code TEXT NOT NULL,
                    snapshot_date TEXT NOT NULL,
                    attended INTEGER NOT NULL,
                    conducted INTEGER NOT NULL,
                    percentage REAL NOT NULL,
                    FOREIGN KEY (subject_code) REFERENCES attendance (subject_code) ON DELETE CASCADE
                );

                CREATE TABLE IF NOT EXISTS isa_marks (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    subject_code TEXT NOT NULL,
                    subject_name TEXT NOT NULL,
                    semester TEXT DEFAULT '',
                    credits REAL DEFAULT 4.0,
                    isa1_score REAL,
                    isa1_max REAL DEFAULT 40.0,
                    isa1_weight REAL DEFAULT 20.0,
                    isa2_score REAL,
                    isa2_max REAL DEFAULT 40.0,
                    isa2_weight REAL DEFAULT 20.0,
                    assignment_score REAL,
                    assignment_max REAL DEFAULT 10.0,
                    assignment_weight REAL DEFAULT 10.0,
                    project_or_lab REAL,
                    project_max REAL DEFAULT 20.0,
                    project_weight REAL DEFAULT 20.0,
                    cie_total REAL,
                    expected_esa REAL,
                    esa_max REAL DEFAULT 100.0,
                    esa_weight REAL DEFAULT 50.0,
                    total_max REAL DEFAULT 0.0,
                    target_grade TEXT DEFAULT 'S',
                    is_cie BOOLEAN DEFAULT 0,
                    source TEXT DEFAULT 'scraped',
                    updated_at TEXT NOT NULL,
                    UNIQUE(subject_code, semester)
                );

                CREATE TABLE IF NOT EXISTS timetable (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    day_of_week INTEGER NOT NULL, -- 0=Monday, 6=Sunday
                    period_number INTEGER NOT NULL,
                    start_time TEXT,
                    end_time TEXT,
                    subject_code TEXT,
                    subject_name TEXT NOT NULL,
                    room TEXT,
                    is_lab BOOLEAN DEFAULT 0
                );

                CREATE TABLE IF NOT EXISTS assignments (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    subject TEXT NOT NULL,
                    due_date TEXT NOT NULL,
                    priority TEXT DEFAULT 'medium', -- low, medium, high
                    status TEXT DEFAULT 'pending',   -- pending, completed
                    notes TEXT,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS bookmarks (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    file_path TEXT UNIQUE NOT NULL,
                    title TEXT NOT NULL,
                    page_number INTEGER DEFAULT 1,
                    notes TEXT,
                    breadcrumb TEXT DEFAULT '',
                    created_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS recent_files (
                    file_path TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    breadcrumb TEXT,
                    last_page INTEGER DEFAULT 1,
                    last_viewed_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS study_sessions (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    mode TEXT NOT NULL, -- focus, short, long
                    duration_seconds INTEGER NOT NULL,
                    subject TEXT,
                    completed_at TEXT NOT NULL,
                    notes TEXT
                );

                CREATE TABLE IF NOT EXISTS settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS slide_text_cache (
                    file_path TEXT PRIMARY KEY,
                    mtime REAL NOT NULL,
                    size INTEGER NOT NULL,
                    page_count INTEGER NOT NULL DEFAULT 0,
                    pages_json TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS page_notes (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    file_path TEXT NOT NULL,
                    page_number INTEGER NOT NULL DEFAULT 1,
                    title TEXT DEFAULT '',
                    breadcrumb TEXT DEFAULT '',
                    pinned INTEGER NOT NULL DEFAULT 0,
                    note_text TEXT NOT NULL DEFAULT '',
                    updated_at TEXT NOT NULL,
                    UNIQUE(file_path, page_number)
                );
            """)
            conn.commit()

    def _migrate_schema(self) -> None:
        """Safely ensure new columns and tables exist without data loss."""
        with self.get_connection() as conn:
            try:
                cols = [r["name"] for r in conn.execute("PRAGMA table_info(attendance)").fetchall()]
                if "semester" not in cols:
                    conn.execute("ALTER TABLE attendance ADD COLUMN semester TEXT DEFAULT ''")

                bm_cols = [r["name"] for r in conn.execute("PRAGMA table_info(bookmarks)").fetchall()]
                if "breadcrumb" not in bm_cols:
                    conn.execute("ALTER TABLE bookmarks ADD COLUMN breadcrumb TEXT DEFAULT ''")

                isa_cols = [r["name"] for r in conn.execute("PRAGMA table_info(isa_marks)").fetchall()]
                if "expected_esa" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN expected_esa REAL")
                if "target_grade" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN target_grade TEXT DEFAULT 'S'")
                if "is_cie" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN is_cie BOOLEAN DEFAULT 0")
                if "isa1_weight" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN isa1_weight REAL DEFAULT 20.0")
                if "isa2_weight" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN isa2_weight REAL DEFAULT 20.0")
                if "assignment_weight" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN assignment_weight REAL DEFAULT 10.0")
                # Normalize retired 22.5 ISA weight defaults to PESU 20/20/10
                conn.execute("""
                    UPDATE isa_marks
                    SET isa1_weight = 20.0, isa2_weight = 20.0, assignment_weight = 10.0
                    WHERE ABS(COALESCE(isa1_weight, 0) - 22.5) < 0.01
                      AND ABS(COALESCE(isa2_weight, 0) - 22.5) < 0.01
                      AND ABS(COALESCE(assignment_weight, 0) - 5.0) < 0.01
                """)
                conn.execute("UPDATE isa_marks SET isa1_weight = 20.0 WHERE ABS(COALESCE(isa1_weight, 0) - 22.5) < 0.01")
                conn.execute("UPDATE isa_marks SET isa2_weight = 20.0 WHERE ABS(COALESCE(isa2_weight, 0) - 22.5) < 0.01")
                if "esa_max" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN esa_max REAL DEFAULT 100.0")
                if "esa_weight" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN esa_weight REAL DEFAULT 50.0")
                if "total_max" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN total_max REAL DEFAULT 0.0")
                if "project_weight" not in isa_cols:
                    conn.execute("ALTER TABLE isa_marks ADD COLUMN project_weight REAL DEFAULT 20.0")

                # Clean legacy attendance records where semester was empty
                conn.execute("""
                    UPDATE attendance 
                    SET semester = 'Sem-1' 
                    WHERE (semester IS NULL OR semester = '') 
                      AND (subject_code LIKE '%141%' OR subject_code LIKE '%151%' OR subject_code LIKE '%121%' OR subject_code LIKE 'UE__CS1%' OR subject_code LIKE 'UE__EE1%' OR subject_code LIKE 'UE__MA1%' OR subject_code LIKE 'UE__PH1%' OR subject_code LIKE 'UE__ME1%')
                """)
                conn.execute("""
                    UPDATE attendance 
                    SET semester = 'Sem-3' 
                    WHERE (semester IS NULL OR semester = '') 
                      AND (subject_code LIKE '%242%' OR subject_code LIKE '%243%' OR subject_code LIKE '%251%' OR subject_code LIKE '%252%' OR subject_code LIKE 'UE__CS2%' OR subject_code LIKE 'UE__MA2%')
                """)

                # Clean legacy isa_marks records where semester was empty
                conn.execute("""
                    UPDATE isa_marks 
                    SET semester = 'Sem-1' 
                    WHERE (semester IS NULL OR semester = '') 
                      AND (subject_code LIKE '%141%' OR subject_code LIKE '%151%' OR subject_code LIKE '%121%' OR subject_code LIKE 'UE__CS1%' OR subject_code LIKE 'UE__EE1%' OR subject_code LIKE 'UE__MA1%' OR subject_code LIKE 'UE__PH1%' OR subject_code LIKE 'UE__ME1%')
                """)
                conn.execute("""
                    UPDATE isa_marks 
                    SET semester = 'Sem-3' 
                    WHERE (semester IS NULL OR semester = '') 
                      AND (subject_code LIKE '%242%' OR subject_code LIKE '%243%' OR subject_code LIKE '%251%' OR subject_code LIKE '%252%' OR subject_code LIKE 'UE__CS2%' OR subject_code LIKE 'UE__MA2%' OR subject_code LIKE 'UZ__UZ2%')
                """)

                # Clean legacy timetable records if they contain 'ttSubject'
                tt_rows = conn.execute("SELECT id, subject_code, subject_name, start_time, end_time FROM timetable").fetchall()
                for r in tt_rows:
                    raw_name = r["subject_name"] or ""
                    code = r["subject_code"] or ""
                    st = r["start_time"] or ""
                    et = r["end_time"] or ""

                    needs_update = False
                    cleaned_name = re.sub(r'^(?:ttSubject)?[_&]+', '', raw_name).strip()
                    if cleaned_name != raw_name:
                        needs_update = True

                    m = re.match(r'^([A-Z0-9]{5,12})\s*[-–—:]\s*(.+)$', cleaned_name, re.IGNORECASE)
                    if m:
                        code = m.group(1).strip()
                        cleaned_name = m.group(2).strip()
                        needs_update = True

                    if cleaned_name.isupper():
                        words = cleaned_name.split()
                        cleaned_name = " ".join(
                            w.upper() if w.lower() in ("ai", "i", "ii", "iii", "iv", "ml", "os", "dsa")
                            else (w.lower() if w.lower() in ("and", "for", "in", "of", "to", "the", "its", "with")
                                  else w.capitalize())
                            for w in words
                        )
                        needs_update = True

                    # Remove seconds from time: '08:00:16 AM' -> '08:00 AM'
                    new_st = re.sub(r'^(\d{1,2}:\d{2}):\d{2}(\s*[AP]M)?$', r'\1\2', st.strip())
                    new_et = re.sub(r'^(\d{1,2}:\d{2}):\d{2}(\s*[AP]M)?$', r'\1\2', et.strip())
                    new_st = re.sub(r'^(\d{1,2})\s*([AP]M)$', r'\1:00 \2', new_st)
                    new_et = re.sub(r'^(\d{1,2})\s*([AP]M)$', r'\1:00 \2', new_et)
                    if new_st != st or new_et != et:
                        needs_update = True

                    if needs_update:
                        conn.execute(
                            "UPDATE timetable SET subject_code = ?, subject_name = ?, start_time = ?, end_time = ? WHERE id = ?",
                            (code, cleaned_name, new_st, new_et, r["id"])
                        )

                conn.commit()
            except Exception as e:
                logger.warning("DB migration check: %s", e)

    # --- Student Profile ---
    def get_profile(self) -> Optional[Dict[str, Any]]:
        with self.get_connection() as conn:
            row = conn.execute("SELECT * FROM student_profile WHERE id = 1").fetchone()
            if not row:
                return None
            data = dict(row)

            changed = False
            # Clean SRN if prefixed with "SRN :" or "Roll :"
            srn_raw = data.get("srn") or ""
            srn_clean = re.sub(r'^(?:SRN\s*:\s*|Roll\s*:\s*)', '', srn_raw, flags=re.IGNORECASE).strip()
            if srn_clean != srn_raw:
                data["srn"] = srn_clean
                changed = True

            # If semester is empty or "–", infer latest from isa_marks / attendance
            if not data.get("semester") or data.get("semester") in ("–", "-", ""):
                try:
                    sem_row = conn.execute("""
                        SELECT semester FROM isa_marks WHERE semester IS NOT NULL AND semester != ''
                        UNION
                        SELECT semester FROM attendance WHERE semester IS NOT NULL AND semester != ''
                        ORDER BY semester DESC LIMIT 1
                    """).fetchone()
                    if sem_row and sem_row[0]:
                        data["semester"] = sem_row[0]
                        changed = True
                    else:
                        data["semester"] = "Sem-3"
                        changed = True
                except Exception:
                    data["semester"] = "Sem-3"

            # If branch is empty or generic "Engineering", infer from SRN code
            if not data.get("branch") or data.get("branch") in ("Engineering", "–", "-"):
                branch_map = {
                    "CS": "Computer Science and Engineering",
                    "EC": "Electronics and Communication Engineering",
                    "EE": "Electrical and Electronics Engineering",
                    "ME": "Mechanical Engineering",
                    "BT": "Biotechnology",
                    "AI": "Artificial Intelligence & Machine Learning",
                    "AM": "Artificial Intelligence & Machine Learning",
                    "IS": "Information Science and Engineering",
                    "DS": "Data Science",
                    "CV": "Civil Engineering",
                    "CH": "Chemical Engineering",
                }
                match = re.search(r'PES\d(?:UG|PG)\d\d([A-Z]{2})', data.get("srn", ""), re.IGNORECASE)
                if match and match.group(1).upper() in branch_map:
                    data["branch"] = branch_map[match.group(1).upper()]
                    changed = True
                else:
                    data["branch"] = "Computer Science and Engineering"
                    changed = True

            # Campus refinement
            if not data.get("campus") or data.get("campus") in ("PES University", "–", "-"):
                if "PES2" in (data.get("srn") or "").upper():
                    data["campus"] = "PES University (Electronic City)"
                else:
                    data["campus"] = "PES University (Ring Road)"
                changed = True

            # Persist back inferred fields if changed
            if changed:
                try:
                    conn.execute("""
                        UPDATE student_profile SET
                            srn = ?,
                            semester = ?,
                            branch = ?,
                            campus = ?,
                            updated_at = ?
                        WHERE id = 1
                    """, (
                        data.get("srn"),
                        data.get("semester"),
                        data.get("branch"),
                        data.get("campus"),
                        datetime.now(timezone.utc).isoformat()
                    ))
                    conn.commit()
                except Exception as e:
                    logger.debug("Could not persist auto-resolved profile fields: %s", e)

            return data

    def save_profile(self, profile_data: Dict[str, Any]) -> None:
        now = datetime.now(timezone.utc).isoformat()
        with self.get_connection() as conn:
            conn.execute("""
                INSERT INTO student_profile (
                    id, name, srn, prn, branch, semester, section, campus, email, avatar_url, auth_provider, updated_at
                ) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    srn = excluded.srn,
                    prn = excluded.prn,
                    branch = excluded.branch,
                    semester = excluded.semester,
                    section = excluded.section,
                    campus = excluded.campus,
                    email = excluded.email,
                    avatar_url = excluded.avatar_url,
                    auth_provider = excluded.auth_provider,
                    updated_at = excluded.updated_at
            """, (
                profile_data.get("name"),
                profile_data.get("srn"),
                profile_data.get("prn"),
                profile_data.get("branch"),
                profile_data.get("semester"),
                profile_data.get("section"),
                profile_data.get("campus"),
                profile_data.get("email"),
                profile_data.get("avatar_url"),
                profile_data.get("auth_provider", "credentials"),
                now
            ))
            conn.commit()

    def clear_profile(self) -> None:
        with self.get_connection() as conn:
            conn.execute("DELETE FROM student_profile WHERE id = 1")
            conn.commit()

    # --- Attendance ---
    def get_all_attendance(self, semester: Optional[str] = None) -> List[Dict[str, Any]]:
        with self.get_connection() as conn:
            if semester and semester.strip() and semester.strip().lower() not in ("all", "all semesters", "all_semesters"):
                rows = conn.execute(
                    "SELECT * FROM attendance WHERE LOWER(semester) = LOWER(?) ORDER BY subject_name ASC",
                    (semester.strip(),)
                ).fetchall()
            else:
                rows = conn.execute("SELECT * FROM attendance ORDER BY semester ASC, subject_name ASC").fetchall()
            return [dict(r) for r in rows]

    def get_attendance(self, subject_code: str) -> Optional[Dict[str, Any]]:
        with self.get_connection() as conn:
            row = conn.execute("SELECT * FROM attendance WHERE subject_code = ?", (subject_code,)).fetchone()
            return dict(row) if row else None

    def upsert_attendance(
        self,
        subject_code: str,
        subject_name: str,
        attended: int,
        conducted: int,
        target_percentage: float = 75.0,
        source: str = "scraped",
        semester: str = ""
    ) -> None:
        pct = (attended / conducted * 100.0) if conducted > 0 else 0.0
        now = datetime.now(timezone.utc).isoformat()
        with self.get_connection() as conn:
            conn.execute("""
                INSERT INTO attendance (
                    subject_code, subject_name, semester, attended, conducted, percentage, target_percentage, source, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(subject_code) DO UPDATE SET
                    subject_name = excluded.subject_name,
                    semester = CASE WHEN excluded.semester != '' THEN excluded.semester ELSE attendance.semester END,
                    attended = excluded.attended,
                    conducted = excluded.conducted,
                    percentage = excluded.percentage,
                    target_percentage = CASE WHEN excluded.source = 'manual' THEN excluded.target_percentage ELSE COALESCE(attendance.target_percentage, excluded.target_percentage) END,
                    source = excluded.source,
                    updated_at = excluded.updated_at
            """, (subject_code, subject_name, semester, attended, conducted, round(pct, 2), target_percentage, source, now))

            # Record snapshot in history
            today = datetime.now(timezone.utc).strftime("%Y-%m-%d")
            conn.execute("""
                INSERT INTO attendance_history (subject_code, snapshot_date, attended, conducted, percentage)
                VALUES (?, ?, ?, ?, ?)
            """, (subject_code, today, attended, conducted, round(pct, 2)))
            conn.commit()

    def set_attendance_target(self, subject_code: str, target: float) -> None:
        with self.get_connection() as conn:
            conn.execute("UPDATE attendance SET target_percentage = ? WHERE subject_code = ?", (target, subject_code))
            conn.commit()

    def delete_attendance(self, subject_code: str) -> None:
        with self.get_connection() as conn:
            conn.execute("DELETE FROM attendance WHERE subject_code = ?", (subject_code,))
            conn.commit()

    def clear_attendance(self, semester: Optional[str] = None) -> None:
        with self.get_connection() as conn:
            if semester and semester.strip():
                conn.execute("DELETE FROM attendance WHERE semester = ?", (semester.strip(),))
            else:
                conn.execute("DELETE FROM attendance")
            conn.commit()

    # --- ISA Results & Marks ---
    def get_isa_marks(self, semester: Optional[str] = None) -> List[Dict[str, Any]]:
        with self.get_connection() as conn:
            if semester and semester.strip() and semester.strip().lower() not in ("all", "all semesters", "all_semesters"):
                rows = conn.execute(
                    "SELECT * FROM isa_marks WHERE LOWER(semester) = LOWER(?) ORDER BY subject_name ASC",
                    (semester.strip(),)
                ).fetchall()
            else:
                rows = conn.execute("SELECT * FROM isa_marks ORDER BY semester ASC, subject_name ASC").fetchall()
            return [dict(r) for r in rows]

    def upsert_isa_marks(
        self,
        subject_code: str,
        subject_name: str,
        semester: str = "",
        credits: float = 4.0,
        isa1_score: Optional[float] = None,
        isa1_max: float = 40.0,
        isa1_weight: float = 20.0,
        isa2_score: Optional[float] = None,
        isa2_max: float = 40.0,
        isa2_weight: float = 20.0,
        assignment_score: Optional[float] = None,
        assignment_max: float = 10.0,
        assignment_weight: float = 10.0,
        project_or_lab: Optional[float] = None,
        project_max: float = 20.0,
        project_weight: float = 20.0,
        cie_total: Optional[float] = None,
        expected_esa: Optional[float] = None,
        esa_max: Optional[float] = None,
        esa_weight: float = 50.0,
        total_max: Optional[float] = None,
        target_grade: str = "S",
        is_cie: Optional[bool] = None,
        source: str = "scraped"
    ) -> None:
        now = datetime.now(timezone.utc).isoformat()
        w1 = float(isa1_weight if isa1_weight is not None else 20.0)
        w2 = float(isa2_weight if isa2_weight is not None else 20.0)
        wa = float(assignment_weight if assignment_weight is not None else 10.0)
        wlab = float(project_weight if project_weight is not None else 20.0)
        we = float(esa_weight if esa_weight is not None else 50.0)
        tmax = float(total_max) if (total_max is not None and float(total_max) > 0) else 0.0
        is_five_cr = abs(float(credits or 4.0) - 5.0) < 0.01
        resolved_esa_max = float(esa_max) if (esa_max is not None and esa_max > 0) else (50.0 if is_cie else 100.0)

        if cie_total is None or cie_total == 0:
            m2 = isa2_max if (isa2_max and isa2_max > 0) else isa1_max
            c1 = (isa1_score / isa1_max * w1) if (isa1_score is not None and isa1_max > 0) else 0.0
            c2 = (isa2_score / m2 * w2) if (isa2_score is not None and m2 and m2 > 0) else 0.0
            asg_raw = assignment_score if assignment_score is not None else 0.0
            asg_m = assignment_max if assignment_max and assignment_max > 0 else 10.0
            asg_contrib = (asg_raw / asg_m) * wa
            proj_raw = project_or_lab if project_or_lab is not None else 0.0
            proj_m = project_max if project_max and project_max > 0 else 20.0
            if is_five_cr:
                proj_contrib = (proj_raw / proj_m) * wlab
                cie_cap = max(1.0, w1 + w2 + wa + wlab)
            else:
                proj_contrib = (proj_raw / proj_m) * wa if (project_or_lab is not None and proj_raw > 0 and assignment_score is None) else 0.0
                cie_cap = max(1.0, w1 + w2 + wa)
            cie_total = round(min(cie_cap, c1 + c2 + asg_contrib + proj_contrib), 2)

        is_cie_val = 1 if is_cie else 0

        with self.get_connection() as conn:
            conn.execute("""
                INSERT INTO isa_marks (
                    subject_code, subject_name, semester, credits,
                    isa1_score, isa1_max, isa1_weight,
                    isa2_score, isa2_max, isa2_weight,
                    assignment_score, assignment_max, assignment_weight,
                    project_or_lab, project_max, project_weight,
                    cie_total, expected_esa, esa_max, esa_weight, total_max,
                    target_grade, is_cie, source, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(subject_code, semester) DO UPDATE SET
                    subject_name = CASE WHEN isa_marks.source = 'manual' AND TRIM(COALESCE(isa_marks.subject_name, '')) != '' THEN isa_marks.subject_name ELSE COALESCE(NULLIF(excluded.subject_name, ''), isa_marks.subject_name) END,
                    credits = CASE WHEN excluded.source = 'manual' THEN excluded.credits ELSE COALESCE(isa_marks.credits, excluded.credits) END,
                    isa1_score = COALESCE(excluded.isa1_score, isa_marks.isa1_score),
                    isa1_max = CASE WHEN excluded.source = 'manual' OR isa_marks.source != 'manual' THEN excluded.isa1_max ELSE COALESCE(isa_marks.isa1_max, excluded.isa1_max) END,
                    isa1_weight = CASE WHEN excluded.source = 'manual' THEN excluded.isa1_weight ELSE COALESCE(isa_marks.isa1_weight, excluded.isa1_weight) END,
                    isa2_score = COALESCE(excluded.isa2_score, isa_marks.isa2_score),
                    isa2_max = CASE WHEN excluded.source = 'manual' OR isa_marks.source != 'manual' THEN excluded.isa2_max ELSE COALESCE(isa_marks.isa2_max, excluded.isa2_max) END,
                    isa2_weight = CASE WHEN excluded.source = 'manual' THEN excluded.isa2_weight ELSE COALESCE(isa_marks.isa2_weight, excluded.isa2_weight) END,
                    assignment_score = COALESCE(excluded.assignment_score, isa_marks.assignment_score),
                    assignment_max = CASE WHEN excluded.source = 'manual' OR isa_marks.source != 'manual' THEN excluded.assignment_max ELSE COALESCE(isa_marks.assignment_max, excluded.assignment_max) END,
                    assignment_weight = CASE WHEN excluded.source = 'manual' THEN excluded.assignment_weight ELSE COALESCE(isa_marks.assignment_weight, excluded.assignment_weight) END,
                    project_or_lab = COALESCE(excluded.project_or_lab, isa_marks.project_or_lab),
                    project_max = CASE WHEN excluded.source = 'manual' THEN excluded.project_max ELSE COALESCE(isa_marks.project_max, excluded.project_max) END,
                    project_weight = CASE WHEN excluded.source = 'manual' THEN excluded.project_weight ELSE COALESCE(isa_marks.project_weight, excluded.project_weight) END,
                    cie_total = COALESCE(excluded.cie_total, isa_marks.cie_total),
                    expected_esa = COALESCE(excluded.expected_esa, isa_marks.expected_esa),
                    esa_max = CASE WHEN excluded.source = 'manual' THEN excluded.esa_max ELSE COALESCE(isa_marks.esa_max, excluded.esa_max) END,
                    esa_weight = CASE WHEN excluded.source = 'manual' THEN excluded.esa_weight ELSE COALESCE(isa_marks.esa_weight, excluded.esa_weight) END,
                    total_max = CASE WHEN excluded.source = 'manual' THEN excluded.total_max ELSE COALESCE(isa_marks.total_max, excluded.total_max) END,
                    target_grade = COALESCE(excluded.target_grade, isa_marks.target_grade),
                    is_cie = CASE WHEN excluded.source = 'manual' THEN excluded.is_cie ELSE COALESCE(isa_marks.is_cie, excluded.is_cie) END,
                    source = CASE WHEN excluded.source = 'manual' THEN 'manual' WHEN isa_marks.source = 'manual' THEN 'manual' ELSE excluded.source END,
                    updated_at = excluded.updated_at
            """, (
                subject_code, subject_name, semester, credits,
                isa1_score, isa1_max, w1,
                isa2_score, isa2_max, w2,
                assignment_score, assignment_max, wa,
                project_or_lab, project_max, wlab,
                cie_total, expected_esa, resolved_esa_max, we, tmax,
                target_grade or "S", is_cie_val, source, now
            ))
            conn.commit()

    def delete_isa_marks(self, subject_code: str, semester: Optional[str] = None) -> None:
        with self.get_connection() as conn:
            if semester is not None and semester.strip():
                conn.execute(
                    "DELETE FROM isa_marks WHERE subject_code = ? AND LOWER(semester) = LOWER(?)",
                    (subject_code, semester.strip())
                )
            else:
                conn.execute("DELETE FROM isa_marks WHERE subject_code = ?", (subject_code,))
            conn.commit()

    def clear_isa_marks(self, semester: Optional[str] = None) -> None:
        with self.get_connection() as conn:
            if semester and semester.strip() and semester.strip().lower() not in ("all", "all semesters"):
                conn.execute("DELETE FROM isa_marks WHERE LOWER(semester) = LOWER(?)", (semester.strip(),))
            else:
                conn.execute("DELETE FROM isa_marks")
            conn.commit()

    # --- Timetable ---
    def get_timetable(self, day_of_week: Optional[int] = None) -> List[Dict[str, Any]]:
        with self.get_connection() as conn:
            if day_of_week is not None:
                rows = conn.execute(
                    "SELECT * FROM timetable WHERE day_of_week = ? ORDER BY period_number ASC",
                    (day_of_week,)
                ).fetchall()
            else:
                rows = conn.execute("SELECT * FROM timetable ORDER BY day_of_week ASC, period_number ASC").fetchall()
            return [dict(r) for r in rows]

    def set_timetable_entry(
        self,
        day_of_week: int,
        period_number: int,
        subject_name: str,
        subject_code: str = "",
        start_time: str = "",
        end_time: str = "",
        room: str = "",
        is_lab: bool = False
    ) -> int:
        with self.get_connection() as conn:
            cursor = conn.execute("""
                INSERT INTO timetable (day_of_week, period_number, start_time, end_time, subject_code, subject_name, room, is_lab)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, (day_of_week, period_number, start_time, end_time, subject_code, subject_name, room, 1 if is_lab else 0))
            conn.commit()
            return cursor.lastrowid

    def update_timetable_entry(
        self,
        entry_id: int,
        day_of_week: int,
        period_number: int,
        subject_name: str,
        subject_code: str = "",
        start_time: str = "",
        end_time: str = "",
        room: str = "",
        is_lab: bool = False
    ) -> bool:
        with self.get_connection() as conn:
            cursor = conn.execute("""
                UPDATE timetable SET
                    day_of_week = ?,
                    period_number = ?,
                    start_time = ?,
                    end_time = ?,
                    subject_code = ?,
                    subject_name = ?,
                    room = ?,
                    is_lab = ?
                WHERE id = ?
            """, (day_of_week, period_number, start_time, end_time, subject_code, subject_name, room, 1 if is_lab else 0, entry_id))
            conn.commit()
            return cursor.rowcount > 0

    def delete_timetable_entry(self, entry_id: int) -> bool:
        with self.get_connection() as conn:
            cursor = conn.execute("DELETE FROM timetable WHERE id = ?", (entry_id,))
            conn.commit()
            return cursor.rowcount > 0

    def clear_timetable(self, day_of_week: Optional[int] = None) -> None:
        with self.get_connection() as conn:
            if day_of_week is not None:
                conn.execute("DELETE FROM timetable WHERE day_of_week = ?", (day_of_week,))
            else:
                conn.execute("DELETE FROM timetable")
            conn.commit()

    # --- Assignments ---
    def get_assignments(self) -> List[Dict[str, Any]]:
        with self.get_connection() as conn:
            rows = conn.execute("SELECT * FROM assignments ORDER BY (status = 'completed') ASC, due_date ASC").fetchall()
            return [dict(r) for r in rows]

    def save_assignment(
        self,
        assignment_id: str,
        title: str,
        subject: str,
        due_date: str,
        priority: str = "medium",
        status: str = "pending",
        notes: str = "",
        updated_at: Optional[str] = None,
    ) -> None:
        now = updated_at or datetime.now(timezone.utc).isoformat()
        with self.get_connection() as conn:
            conn.execute("""
                INSERT INTO assignments (id, title, subject, due_date, priority, status, notes, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    subject = excluded.subject,
                    due_date = excluded.due_date,
                    priority = excluded.priority,
                    status = excluded.status,
                    notes = excluded.notes,
                    updated_at = excluded.updated_at
            """, (assignment_id, title, subject, due_date, priority, status, notes, now, now))
            conn.commit()

    def update_assignment(
        self,
        assignment_id: str,
        title: str,
        subject: str,
        due_date: str,
        priority: str = "medium",
        status: Optional[str] = None,
        notes: str = ""
    ) -> bool:
        now = datetime.now(timezone.utc).isoformat()
        with self.get_connection() as conn:
            if status is not None:
                cursor = conn.execute("""
                    UPDATE assignments
                    SET title = ?, subject = ?, due_date = ?, priority = ?, status = ?, notes = ?, updated_at = ?
                    WHERE id = ?
                """, (title, subject, due_date, priority, status, notes, now, assignment_id))
            else:
                cursor = conn.execute("""
                    UPDATE assignments
                    SET title = ?, subject = ?, due_date = ?, priority = ?, notes = ?, updated_at = ?
                    WHERE id = ?
                """, (title, subject, due_date, priority, notes, now, assignment_id))
            conn.commit()
            return cursor.rowcount > 0

    def update_assignment_status(self, assignment_id: str, completed: bool) -> None:
        now = datetime.now(timezone.utc).isoformat()
        status = "completed" if completed else "pending"
        with self.get_connection() as conn:
            conn.execute("UPDATE assignments SET status = ?, updated_at = ? WHERE id = ?", (status, now, assignment_id))
            conn.commit()

    def delete_assignment(self, assignment_id: str) -> None:
        with self.get_connection() as conn:
            conn.execute("DELETE FROM assignments WHERE id = ?", (assignment_id,))
            conn.commit()

    # --- Bookmarks ---
    def get_bookmarks(self) -> List[Dict[str, Any]]:
        with self.get_connection() as conn:
            rows = conn.execute("SELECT * FROM bookmarks ORDER BY created_at DESC").fetchall()
            return [dict(r) for r in rows]

    def add_bookmark(self, file_path: str, title: str, page_number: int = 1, notes: str = "", breadcrumb: str = "") -> None:
        now = datetime.now(timezone.utc).isoformat()
        with self.get_connection() as conn:
            conn.execute("""
                INSERT INTO bookmarks (file_path, title, page_number, notes, breadcrumb, created_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(file_path) DO UPDATE SET
                    title = excluded.title,
                    page_number = excluded.page_number,
                    notes = excluded.notes,
                    breadcrumb = excluded.breadcrumb
            """, (file_path, title, page_number, notes, breadcrumb, now))
            conn.commit()

    def remove_bookmark(self, file_path: str) -> None:
        with self.get_connection() as conn:
            conn.execute("DELETE FROM bookmarks WHERE file_path = ?", (file_path,))
            conn.commit()

    def is_bookmarked(self, file_path: str) -> bool:
        with self.get_connection() as conn:
            row = conn.execute("SELECT 1 FROM bookmarks WHERE file_path = ?", (file_path,)).fetchone()
            return row is not None

    # --- Per-Page Slide Pins & Sticky Notes ---
    def get_page_notes(self, file_path: Optional[str] = None, pinned_only: bool = False) -> List[Dict[str, Any]]:
        query = "SELECT * FROM page_notes"
        clauses = []
        params: List[Any] = []
        if file_path is not None and file_path.strip():
            clauses.append("LOWER(file_path) = LOWER(?)")
            params.append(file_path.strip())
        if pinned_only:
            clauses.append("pinned = 1")
        if clauses:
            query += " WHERE " + " AND ".join(clauses)
        query += " ORDER BY pinned DESC, updated_at DESC, page_number ASC"
        with self.get_connection() as conn:
            rows = conn.execute(query, params).fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["pinned"] = bool(d.get("pinned"))
                out.append(d)
            return out

    def upsert_page_note(
        self,
        file_path: str,
        page_number: int,
        pinned: bool = False,
        note_text: str = "",
        title: str = "",
        breadcrumb: str = "",
        updated_at: Optional[str] = None,
    ) -> Dict[str, Any]:
        clean_path = (file_path or "").strip()
        pg = max(1, int(page_number or 1))
        clean_note = (note_text or "").strip()
        pin_int = 1 if pinned else 0
        now = updated_at or datetime.now(timezone.utc).isoformat()
        with self.get_connection() as conn:
            if pin_int == 0 and not clean_note:
                conn.execute(
                    "DELETE FROM page_notes WHERE LOWER(file_path) = LOWER(?) AND page_number = ?",
                    (clean_path, pg),
                )
                conn.commit()
                return {
                    "file_path": clean_path,
                    "page_number": pg,
                    "title": title,
                    "breadcrumb": breadcrumb,
                    "pinned": False,
                    "note_text": "",
                    "updated_at": now,
                }
            conn.execute("""
                INSERT INTO page_notes (file_path, page_number, title, breadcrumb, pinned, note_text, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(file_path, page_number) DO UPDATE SET
                    title = CASE WHEN excluded.title != '' THEN excluded.title ELSE page_notes.title END,
                    breadcrumb = CASE WHEN excluded.breadcrumb != '' THEN excluded.breadcrumb ELSE page_notes.breadcrumb END,
                    pinned = excluded.pinned,
                    note_text = excluded.note_text,
                    updated_at = excluded.updated_at
            """, (clean_path, pg, title.strip(), breadcrumb.strip(), pin_int, clean_note, now))
            conn.commit()
            row = conn.execute(
                "SELECT * FROM page_notes WHERE LOWER(file_path) = LOWER(?) AND page_number = ?",
                (clean_path, pg),
            ).fetchone()
            res = dict(row) if row else {
                "file_path": clean_path,
                "page_number": pg,
                "title": title,
                "breadcrumb": breadcrumb,
                "pinned": bool(pin_int),
                "note_text": clean_note,
                "updated_at": now,
            }
            res["pinned"] = bool(res.get("pinned"))
            return res

    def delete_page_note(self, file_path: str, page_number: int) -> None:
        with self.get_connection() as conn:
            conn.execute(
                "DELETE FROM page_notes WHERE LOWER(file_path) = LOWER(?) AND page_number = ?",
                ((file_path or "").strip(), max(1, int(page_number or 1))),
            )
            conn.commit()

    # --- Recent Files ---
    def record_recent_file(self, file_path: str, title: str, breadcrumb: str = "", last_page: int = 1) -> None:
        now = datetime.now(timezone.utc).isoformat()
        with self.get_connection() as conn:
            conn.execute("""
                INSERT INTO recent_files (file_path, title, breadcrumb, last_page, last_viewed_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(file_path) DO UPDATE SET
                    title = excluded.title,
                    breadcrumb = excluded.breadcrumb,
                    last_page = excluded.last_page,
                    last_viewed_at = excluded.last_viewed_at
            """, (file_path, title, breadcrumb, last_page, now))
            conn.commit()

    def get_recent_files(self, limit: int = 20) -> List[Dict[str, Any]]:
        with self.get_connection() as conn:
            rows = conn.execute("SELECT * FROM recent_files ORDER BY last_viewed_at DESC LIMIT ?", (limit,)).fetchall()
            return [dict(r) for r in rows]

    def remove_recent_file(self, file_path: str) -> None:
        with self.get_connection() as conn:
            conn.execute("DELETE FROM recent_files WHERE file_path = ?", (file_path,))
            conn.commit()

    # --- Study Sessions & Analytics ---
    def record_study_session(
        self,
        mode: str,
        duration_seconds: int,
        subject: Optional[str] = None,
        notes: str = ""
    ) -> int:
        now = datetime.now(timezone.utc).isoformat()
        with self.get_connection() as conn:
            cursor = conn.execute("""
                INSERT INTO study_sessions (mode, duration_seconds, subject, completed_at, notes)
                VALUES (?, ?, ?, ?, ?)
            """, (mode, duration_seconds, subject, now, notes))
            conn.commit()
            return cursor.lastrowid

    # --- Settings ---
    def get_setting(self, key: str, default: Any = None) -> Any:
        with self.get_connection() as conn:
            row = conn.execute("SELECT value FROM settings WHERE key = ?", (key,)).fetchone()
            if not row:
                return default
            try:
                return json.loads(row["value"])
            except Exception:
                return row["value"]

    def set_setting(self, key: str, value: Any) -> None:
        encoded = json.dumps(value)
        with self.get_connection() as conn:
            conn.execute("""
                INSERT INTO settings (key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
            """, (key, encoded))
            conn.commit()

    def get_all_settings(self) -> Dict[str, Any]:
        with self.get_connection() as conn:
            rows = conn.execute("SELECT key, value FROM settings").fetchall()
            out = {}
            for r in rows:
                try:
                    out[r["key"]] = json.loads(r["value"])
                except Exception:
                    out[r["key"]] = r["value"]
            return out

    # --- Slide Text Cache (for AI Slides Q&A) ---
    def get_slide_index_summary_map(self) -> Dict[str, Dict[str, Any]]:
        """Lightweight metadata-only index lookup (avoids parsing multi-MB pages_json blobs)."""
        with self.get_connection() as conn:
            rows = conn.execute(
                "SELECT file_path, mtime, size, page_count FROM slide_text_cache"
            ).fetchall()
            return {r["file_path"]: dict(r) for r in rows}

    def get_cached_slide_texts_by_paths(self, file_paths: List[str]) -> Dict[str, Dict[str, Any]]:
        """Batch-load cached slide text records for a list of paths in one SQLite round-trip."""
        clean = [fp for fp in file_paths if fp]
        if not clean:
            return {}
        out: Dict[str, Dict[str, Any]] = {}
        with self.get_connection() as conn:
            for start in range(0, len(clean), 400):
                chunk = clean[start:start + 400]
                placeholders = ",".join("?" for _ in chunk)
                rows = conn.execute(
                    f"SELECT * FROM slide_text_cache WHERE file_path IN ({placeholders})",
                    chunk,
                ).fetchall()
                for row in rows:
                    data = dict(row)
                    try:
                        data["pages"] = json.loads(data.get("pages_json") or "[]")
                    except Exception:
                        data["pages"] = []
                    out[data["file_path"]] = data
        return out

    def get_cached_slide_text(self, file_path: str) -> Optional[Dict[str, Any]]:
        with self.get_connection() as conn:
            row = conn.execute(
                "SELECT * FROM slide_text_cache WHERE file_path = ?",
                (file_path,)
            ).fetchone()
            if not row:
                return None
            data = dict(row)
            try:
                data["pages"] = json.loads(data.get("pages_json") or "[]")
            except Exception:
                data["pages"] = []
            return data

    def save_cached_slide_text(
        self,
        file_path: str,
        mtime: float,
        size: int,
        pages: List[Dict[str, Any]]
    ) -> None:
        now = datetime.now(timezone.utc).isoformat()
        with self.get_connection() as conn:
            conn.execute("""
                INSERT INTO slide_text_cache (file_path, mtime, size, page_count, pages_json, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(file_path) DO UPDATE SET
                    mtime = excluded.mtime,
                    size = excluded.size,
                    page_count = excluded.page_count,
                    pages_json = excluded.pages_json,
                    updated_at = excluded.updated_at
            """, (
                file_path,
                mtime,
                size,
                len(pages),
                json.dumps(pages, ensure_ascii=False),
                now
            ))
            conn.commit()

    def clear_slide_text_cache(self) -> None:
        with self.get_connection() as conn:
            conn.execute("DELETE FROM slide_text_cache")
            conn.commit()

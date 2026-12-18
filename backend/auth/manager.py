"""
Authentication and Session Manager for Better PESU Acad.
Provides modular authentication:
1. Direct PESU Academy web session (for slide downloads & live attendance)
2. Mobile API profile sync (for student name, SRN, PRN, branch, semester, section, campus)
3. OpenID Connect / OAuth2 PKCE adapter (for Sign in with PESU)
4. Offline / Guest mode support
Never logs passwords or session tokens.
"""

from __future__ import annotations

import os
import pickle
import re
import time
import logging
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

import requests
from bs4 import BeautifulSoup

from backend.db import Database

logger = logging.getLogger("betterpesu.auth")

PESU_HOST = "https://www.pesuacademy.com"
PESU_ACADEMY = f"{PESU_HOST}/Academy"
MOBILE_LOGIN_URL = f"{PESU_HOST}/MAcademy/mobile/mobilelogin/auth"
MOBILE_DISPATCHER_URL = f"{PESU_HOST}/MAcademy/mobile/dispatcher"

WEB_HEADERS = {
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
    "X-Requested-With": "XMLHttpRequest",
    "Referer": f"{PESU_ACADEMY}/s/studentProfilePESU",
}

MOBILE_HEADERS = {
    "User-Agent": "Mozilla/5.0",
    "X-Client-Type": "MOBILE",
}


@dataclass
class AuthResult:
    success: bool
    message: str
    profile: Optional[Dict[str, Any]] = None
    session_cookies: Optional[Dict[str, str]] = None
    requires_otp: bool = False
    otp_target: Optional[str] = None


class AuthManager:
    def __init__(self, session_file: Path | str, db: Database):
        self.session_file = Path(session_file)
        self.db = db
        self.session = requests.Session()
        self.session.headers.update(WEB_HEADERS)
        self._pending_username: str = ""
        self._pending_password: str = ""
        self._session_check_ts: float = 0.0
        self._session_check_valid: Optional[bool] = None
        self._load_saved_session()

    def _load_saved_session(self) -> bool:
        """Attempt to restore persisted cookies from user data directory."""
        if not self.session_file.is_file():
            return False
        try:
            with open(self.session_file, "rb") as f:
                cookies = pickle.load(f)
                self.session.cookies.update(cookies)
            return True
        except Exception as e:
            logger.warning("Could not load saved session: %s", e)
            return False

    def save_session(self) -> None:
        """Persist session cookies into user data directory."""
        self._session_check_ts = time.monotonic()
        self._session_check_valid = True
        try:
            self.session_file.parent.mkdir(parents=True, exist_ok=True)
            tmp = str(self.session_file) + ".part"
            with open(tmp, "wb") as f:
                pickle.dump(self.session.cookies, f)
            os.replace(tmp, self.session_file)
        except Exception as e:
            logger.warning("Could not save session cookies: %s", e)

    def clear_session(self) -> None:
        """Wipe cookies, saved session file, and profile records."""
        self.session.cookies.clear()
        self._pending_username = ""
        self._pending_password = ""
        self._session_check_ts = 0.0
        self._session_check_valid = False
        if self.session_file.is_file():
            try:
                self.session_file.unlink()
            except OSError:
                pass
        self.db.clear_profile()

    @staticmethod
    def _is_authenticated_response(response: requests.Response) -> bool:
        """Return True only if response represents an authenticated PESU Academy page."""
        if response.status_code != 200:
            return False
        text = response.text or ""
        url = (response.url or "").lower()
        if "sessionexpired" in url or "sessionexpired" in text.lower():
            return False
        if "j_spring_security_check" in text:
            return False
        if 'name="j_username"' in text or "name='j_username'" in text or 'id="j_scriptusername"' in text:
            return False
        return True

    def _fetch_verified_profile_page(self) -> Optional[requests.Response]:
        """Verify active session against studentProfilePESU without following login redirects."""
        try:
            r = self.session.get(
                f"{PESU_ACADEMY}/s/studentProfilePESU",
                headers=WEB_HEADERS,
                timeout=5,
                allow_redirects=False
            )
            if self._is_authenticated_response(r):
                return r
            return None
        except Exception:
            return None

    def is_session_valid(self, force: bool = False) -> bool:
        """Verify whether the current session cookies can access PESU Academy (with short TTL cache)."""
        if not self.session.cookies:
            self._session_check_valid = False
            return False
        now = time.monotonic()
        if (
            not force
            and self._session_check_valid is not None
            and (now - self._session_check_ts) < 45.0
        ):
            return self._session_check_valid
        valid = self._fetch_verified_profile_page() is not None
        self._session_check_valid = valid
        self._session_check_ts = now
        return valid

    def _finalize_authenticated_session(
        self,
        username: str,
        password: str,
        profile_html: str,
        fetch_profile: bool = True
    ) -> AuthResult:
        """Persist verified session and optionally sync profile details."""
        self._pending_username = ""
        self._pending_password = ""
        self.save_session()

        profile_data = None
        if fetch_profile:
            profile_data = self.fetch_profile_mobile(username, password) if password else None
            if not profile_data:
                profile_data = self._parse_profile_from_web(profile_html, username)
            if profile_data:
                self.db.save_profile(profile_data)

        return AuthResult(
            success=True,
            message="Successfully authenticated with PESU Academy.",
            profile=profile_data
        )

    def _discard_failed_session(self) -> None:
        """Clear unauthenticated session cookies so failed logins cannot persist."""
        self.session.cookies.clear()
        self._pending_username = ""
        self._pending_password = ""
        if self.session_file.is_file():
            try:
                self.session_file.unlink()
            except OSError:
                pass

    def authenticate_direct(
        self,
        username: str,
        password: str,
        fetch_profile: bool = True
    ) -> AuthResult:
        """
        Authenticate with PESU Academy using credentials.
        Explicitly verifies that the resulting session can access authenticated pages.
        """
        if not username or not password:
            return AuthResult(success=False, message="Username and password are required.")

        try:
            # Start from a clean cookie jar so stale cookies cannot mask auth failures
            self.session.cookies.clear()
            self._pending_username = ""
            self._pending_password = ""

            # Form login should behave like a normal browser navigation, not an AJAX call
            form_get_headers = {
                "User-Agent": WEB_HEADERS["User-Agent"],
                "Referer": f"{PESU_ACADEMY}/",
                "X-Requested-With": None,
            }
            form_post_headers = {
                "User-Agent": WEB_HEADERS["User-Agent"],
                "Referer": f"{PESU_ACADEMY}/",
                "Origin": PESU_HOST,
                "X-Requested-With": None,
            }

            # 1. Fetch CSRF token from login page
            init_res = self.session.get(f"{PESU_ACADEMY}/", headers=form_get_headers, timeout=12)
            soup = BeautifulSoup(init_res.text, "html.parser")
            csrf_elem = soup.find("input", {"name": "_csrf"})
            if not csrf_elem or not csrf_elem.get("value"):
                self._discard_failed_session()
                return AuthResult(success=False, message="Could not retrieve CSRF security token from PESU Academy.")
            csrf = csrf_elem["value"]

            # 2. POST credentials
            login_res = self.session.post(
                f"{PESU_ACADEMY}/j_spring_security_check",
                data={
                    "j_username": username,
                    "j_password": password,
                    "_csrf": csrf,
                },
                headers=form_post_headers,
                timeout=15,
                allow_redirects=True
            )

            # 3. Check if PESU Academy triggered post-password 2FA OTP verification
            otp_match = re.search(r"openPostPasswordOtpModal\(\s*['\"]([^'\"]*)['\"]\s*\)", login_res.text)
            if otp_match or "openPostPasswordOtpModal(" in login_res.text:
                target = otp_match.group(1).strip() if otp_match else ""
                self._pending_username = username
                self._pending_password = password
                msg = (
                    f"Password verified. Enter the OTP sent to {target}."
                    if target
                    else "Password verified. Enter the OTP sent to your registered email/mobile."
                )
                return AuthResult(
                    success=False,
                    message=msg,
                    requires_otp=True,
                    otp_target=target
                )

            # 4. Check explicit login error indicators (e.g. showError('Invalid username or password.'))
            err_match = re.search(r"showError\(\s*['\"]([^'\"]+)['\"]\s*\)", login_res.text)
            if err_match:
                self._discard_failed_session()
                return AuthResult(success=False, message=err_match.group(1))

            if (
                "Invalid Username/Password" in login_res.text
                or "j_spring_security_check" in login_res.text
                or 'name="j_username"' in login_res.text
                or "name='j_username'" in login_res.text
                or "sessionexpired" in (login_res.url or "").lower()
                or "login" in (login_res.url or "").lower()
            ):
                self._discard_failed_session()
                return AuthResult(success=False, message="Invalid PESU username or password.")

            # 5. Mandatory verification: confirm the session can actually access studentProfilePESU
            profile_res = self._fetch_verified_profile_page()
            if profile_res is None:
                self._discard_failed_session()
                return AuthResult(
                    success=False,
                    message="PESU Academy login could not be verified. Please check your username and password."
                )

            return self._finalize_authenticated_session(
                username=username,
                password=password,
                profile_html=profile_res.text,
                fetch_profile=fetch_profile
            )

        except requests.exceptions.Timeout:
            self._discard_failed_session()
            return AuthResult(success=False, message="Connection timed out while contacting PESU Academy.")
        except requests.exceptions.RequestException as e:
            logger.error("Network error during login: %s", type(e).__name__)
            self._discard_failed_session()
            return AuthResult(success=False, message="Network error. Please check your internet connection.")
        except Exception as e:
            logger.exception("Unexpected error during login")
            self._discard_failed_session()
            return AuthResult(success=False, message=f"Authentication error: {str(e)}")

    def verify_post_login_otp(self, otp: str, fetch_profile: bool = True) -> AuthResult:
        """Complete PESU Academy post-password OTP verification when prompted."""
        clean_otp = (otp or "").strip()
        if not clean_otp:
            return AuthResult(success=False, message="Please enter the OTP.", requires_otp=True)
        if not self.session.cookies:
            return AuthResult(success=False, message="Login session expired. Please log in again.")

        try:
            res = self.session.get(
                f"{PESU_ACADEMY}/authUser/verifyPostLoginOtp",
                params={"otp": clean_otp},
                headers={
                    "User-Agent": WEB_HEADERS["User-Agent"],
                    "Referer": f"{PESU_ACADEMY}/",
                    "X-Requested-With": "XMLHttpRequest",
                },
                timeout=15
            )
            data = res.json()
            if data.get("status") != "success":
                msg = data.get("otpMessage") or data.get("message") or "Invalid OTP."
                return AuthResult(success=False, message=msg, requires_otp=True)

            redirect_url = data.get("redirectUrl")
            if redirect_url:
                target_url = redirect_url if redirect_url.startswith("http") else f"{PESU_HOST}{redirect_url}"
                try:
                    self.session.get(
                        target_url,
                        headers={"User-Agent": WEB_HEADERS["User-Agent"], "X-Requested-With": None},
                        timeout=15
                    )
                except Exception:
                    pass

            profile_res = self._fetch_verified_profile_page()
            if profile_res is None:
                self._discard_failed_session()
                return AuthResult(
                    success=False,
                    message="OTP succeeded, but PESU Academy session could not be verified. Please log in again."
                )

            return self._finalize_authenticated_session(
                username=self._pending_username,
                password=self._pending_password,
                profile_html=profile_res.text,
                fetch_profile=fetch_profile
            )
        except Exception as e:
            logger.warning("Post-login OTP verification error: %s", e)
            return AuthResult(success=False, message="OTP verification failed. Please try again.", requires_otp=True)

    def resend_post_login_otp(self) -> Dict[str, Any]:
        """Request a new post-password OTP from PESU Academy."""
        if not self.session.cookies:
            return {"status": "error", "message": "Login session expired. Please log in again."}
        try:
            res = self.session.get(
                f"{PESU_ACADEMY}/authUser/resendPostLoginOtp",
                headers={
                    "User-Agent": WEB_HEADERS["User-Agent"],
                    "Referer": f"{PESU_ACADEMY}/",
                    "X-Requested-With": "XMLHttpRequest",
                },
                timeout=12
            )
            return res.json()
        except Exception as e:
            logger.warning("Could not resend post-login OTP: %s", e)
            return {"status": "error", "message": "Unable to resend OTP."}

    def fetch_profile_mobile(self, username: str, password: str) -> Optional[Dict[str, Any]]:
        """
        Fetch rich profile using the mobile API inspected in pesu-dev/auth.
        """
        try:
            m_session = requests.Session()
            m_session.headers.update(MOBILE_HEADERS)
            res = m_session.post(
                MOBILE_LOGIN_URL,
                data={
                    "j_username": username,
                    "j_password": password,
                    "j_appId": "YES",
                    "instId": "1,6,7,14",
                },
                timeout=10
            )
            if res.status_code != 200:
                return None
            data = res.json()
            if not data.get("status"):
                return None

            token = data.get("access_token") or data.get("token")
            # Query profile dispatcher
            headers = {**MOBILE_HEADERS}
            if token:
                headers["Authorization"] = f"Bearer {token}"

            prof_res = m_session.post(
                MOBILE_DISPATCHER_URL,
                data={"action": "27", "mode": "1", "menuId": "11172"},
                headers=headers,
                timeout=10
            )
            if prof_res.status_code != 200:
                return None
            pdata = prof_res.json()
            student = pdata.get("studentProfile") or pdata.get("data") or {}

            info = student.get("studentInfo") or student
            name = (
                student.get("name")
                or f"{info.get('firstName', '')} {info.get('lastName', '')}".strip()
                or username
            )

            campus_code = student.get("campus") or info.get("campus")
            campus_name = "PES University (Ring Road)" if campus_code == 1 else "PES University (Electronic City)"

            return {
                "name": name,
                "srn": info.get("srn") or student.get("srn") or username,
                "prn": info.get("prn") or student.get("prn") or "",
                "branch": info.get("branch") or student.get("branch") or "",
                "semester": info.get("className") or student.get("semester") or "",
                "section": info.get("sectionName") or student.get("section") or "",
                "campus": campus_name,
                "email": info.get("email") or student.get("email") or "",
                "auth_provider": "pesu_direct"
            }
        except Exception as e:
            logger.debug("Mobile profile fetch fallback: %s", e)
            return None

    def _parse_profile_from_web(self, html: str, fallback_username: str) -> Dict[str, Any]:
        """Extract profile information from web portal HTML."""
        soup = BeautifulSoup(html, "html.parser")
        name_tag = soup.find(id="studentName") or soup.find(class_="user-profile-name")
        name = name_tag.get_text(strip=True) if name_tag else fallback_username

        srn_tag = soup.find(id="studentSRN") or soup.find(string=re.compile(r"PES\d(?:UG|PG)\d\d[A-Z]{2}\d{3}", re.IGNORECASE))
        if srn_tag is not None:
            raw_srn = srn_tag.get_text(strip=True) if hasattr(srn_tag, "get_text") else str(srn_tag).strip()
        else:
            raw_srn = fallback_username
        raw_srn = raw_srn or fallback_username
        srn = re.sub(r'^(?:SRN\s*:\s*|Roll\s*:\s*)', '', raw_srn, flags=re.IGNORECASE).strip()

        # Look for PRN pattern
        prn_match = re.search(r'\b(PES\d{8,14})\b', html)
        prn = prn_match.group(1) if prn_match else ""

        # Campus
        campus = "PES University (Electronic City)" if "PES2" in srn.upper() else "PES University (Ring Road)"

        return {
            "name": name,
            "srn": srn,
            "prn": prn,
            "branch": "",
            "semester": "",
            "section": "",
            "campus": campus,
            "email": "",
            "auth_provider": "pesu_web"
        }

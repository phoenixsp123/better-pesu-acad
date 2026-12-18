"""
Multi-provider AI Slides Assistant & PDF Indexing Engine for Better PESU Acad.
Supports Google Gemini, Anthropic Claude, OpenAI GPT, and any OpenAI-compatible
provider (Groq, OpenRouter, DeepSeek, Mistral, Ollama, etc.).
"""

from __future__ import annotations

import base64
import hashlib
import json
import logging
import math
import os
import re
import time
import urllib.parse
from collections import Counter
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import requests

try:
    from pypdf import PdfReader
except ImportError:
    PdfReader = None

from backend.config import Config
from backend.db import Database
from backend.jobs.pdf_merger import is_combined_pdf

logger = logging.getLogger("betterpesu.ai")

AI_SETTING_KEY = "ai_config"

PROVIDERS_META: Dict[str, Dict[str, Any]] = {
    "gemini": {
        "id": "gemini",
        "label": "Google Gemini",
        "default_model": "gemini-3-flash-preview",
        "models": [
            "gemini-4-hydrogen",
            "gemini-4-neon",
            "gemini-4-carbon",
            "gemini-3.8-flash",
            "gemini-3.6-flash",
            "gemini-3.1-pro-preview",
            "gemini-3-flash-preview",
            "gemini-3.1-flash-lite",
            "gemini-2.5-flash",
            "gemini-2.5-pro",
        ],
        "requires_base_url": False,
        "key_placeholder": "AIzaSy...",
        "help": "Get an API key from Google AI Studio (aistudio.google.com). Click Refresh Models to list all models enabled for your key.",
    },
    "claude": {
        "id": "claude",
        "label": "Anthropic Claude",
        "default_model": "claude-sonnet-4-6",
        "models": [
            "claude-sonnet-4-6",
            "claude-opus-4-6",
            "claude-haiku-4-5",
            "claude-opus-4-5",
            "claude-sonnet-4-20250514",
        ],
        "requires_base_url": False,
        "key_placeholder": "sk-ant-...",
        "help": "Get an API key from Anthropic Console (console.anthropic.com).",
    },
    "openai": {
        "id": "openai",
        "label": "OpenAI GPT",
        "default_model": "gpt-5.4-mini",
        "models": [
            "gpt-5.4",
            "gpt-5.4-mini",
            "gpt-5.4-nano",
            "gpt-5.2",
            "gpt-5-mini",
            "gpt-4o",
            "gpt-4o-mini",
        ],
        "requires_base_url": False,
        "key_placeholder": "sk-...",
        "help": "Get an API key from OpenAI Platform (platform.openai.com).",
    },
    "custom": {
        "id": "custom",
        "label": "Other (OpenAI-Compatible: Groq / OpenRouter / DeepSeek / Ollama)",
        "default_model": "llama-3.3-70b-versatile",
        "models": [
            "gemma4:12b",
            "llama-3.3-70b-versatile",
            "deepseek-chat",
            "mistral-large-latest",
            "qwen2.5:7b",
        ],
        "requires_base_url": True,
        "default_base_url": "https://api.groq.com/openai/v1",
        "presets": [
            {"name": "Groq", "base_url": "https://api.groq.com/openai/v1", "model": "llama-3.3-70b-versatile"},
            {"name": "OpenRouter", "base_url": "https://openrouter.ai/api/v1", "model": "google/gemini-3-flash-preview"},
            {"name": "DeepSeek", "base_url": "https://api.deepseek.com/v1", "model": "deepseek-chat"},
            {"name": "Mistral", "base_url": "https://api.mistral.ai/v1", "model": "mistral-large-latest"},
            {"name": "Ollama (Local)", "base_url": "http://localhost:11434/v1", "model": "gemma4:12b"},
        ],
        "key_placeholder": "gsk_... / sk-or-... / blank for Ollama",
        "help": "Works with any OpenAI-compatible endpoint (Ollama requires no API key).",
    },
}

STOP_WORDS = {
    "a", "an", "and", "are", "as", "at", "be", "by", "can", "do", "does",
    "explain", "for", "from", "give", "how", "i", "in", "into", "is", "it",
    "its", "me", "my", "of", "on", "or", "please", "tell", "that", "the",
    "their", "them", "these", "this", "to", "what", "when", "where", "which",
    "who", "why", "will", "with", "you", "your", "about", "all", "slide",
    "slides", "pdf", "pdfs", "lecture", "lectures", "notes", "summary",
    "summarize", "available", "question", "questions",
}


def mask_api_key(key: str) -> str:
    k = (key or "").strip()
    if not k:
        return ""
    if len(k) <= 8:
        return "•" * len(k)
    return f"{k[:4]}••••{k[-4:]}"


def tokenize(text: str) -> List[str]:
    return [
        tok for tok in re.findall(r"[a-z0-9]{2,}", (text or "").lower())
        if tok not in STOP_WORDS
    ]


class SlideAIService:
    """Indexes local PDF slides and answers questions via configurable AI providers."""

    def __init__(self, config: Config, db: Database):
        self.config = config
        self.db = db

    # --- Configuration ---
    def _load_raw_config(self) -> Dict[str, Any]:
        stored = self.db.get_setting(AI_SETTING_KEY, {})
        if not isinstance(stored, dict):
            stored = {}

        provider = stored.get("provider", "gemini")
        if provider not in PROVIDERS_META:
            provider = "gemini"

        keys = stored.get("keys") if isinstance(stored.get("keys"), dict) else {}
        models = stored.get("models") if isinstance(stored.get("models"), dict) else {}
        base_urls = stored.get("base_urls") if isinstance(stored.get("base_urls"), dict) else {}

        # Backwards-compat if flat api_key/model were stored
        if stored.get("api_key") and not keys.get(provider):
            keys[provider] = stored["api_key"]
        if stored.get("model") and not models.get(provider):
            models[provider] = stored["model"]
        if stored.get("base_url") and not base_urls.get(provider):
            base_urls[provider] = stored["base_url"]

        active_model = (models.get(provider) or PROVIDERS_META[provider]["default_model"]).strip()
        active_key = (keys.get(provider) or "").strip()
        active_base_url = (base_urls.get(provider) or PROVIDERS_META[provider].get("default_base_url", "")).strip()

        return {
            "provider": provider,
            "model": active_model,
            "api_key": active_key,
            "base_url": active_base_url,
            "temperature": float(stored.get("temperature", 0.3)),
            "keys": keys,
            "models": models,
            "base_urls": base_urls,
        }

    def get_public_config(self) -> Dict[str, Any]:
        cfg = self._load_raw_config()
        keys = cfg["keys"]
        models = cfg["models"]
        base_urls = cfg["base_urls"]
        configured = {p: bool((keys.get(p) or "").strip()) for p in PROVIDERS_META}
        masked_keys = {p: mask_api_key(keys.get(p) or "") for p in PROVIDERS_META}
        resolved_models = {
            p: (models.get(p) or PROVIDERS_META[p]["default_model"])
            for p in PROVIDERS_META
        }
        resolved_urls = {
            p: (base_urls.get(p) or PROVIDERS_META[p].get("default_base_url", ""))
            for p in PROVIDERS_META
        }
        return {
            "provider": cfg["provider"],
            "model": cfg["model"],
            "base_url": cfg["base_url"],
            "temperature": cfg["temperature"],
            "has_api_key": bool(cfg["api_key"]),
            "api_key_masked": mask_api_key(cfg["api_key"]),
            "configured_providers": configured,
            "masked_keys": masked_keys,
            "provider_models": resolved_models,
            "provider_base_urls": resolved_urls,
            "providers_meta": PROVIDERS_META,
        }

    def save_config(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        current = self._load_raw_config()
        provider = (payload.get("provider") or current["provider"]).strip().lower()
        if provider not in PROVIDERS_META:
            raise ValueError(f"Unsupported AI provider: {provider}")

        keys = dict(current["keys"])
        models = dict(current["models"])
        base_urls = dict(current["base_urls"])

        if "clear_api_key" in payload and payload["clear_api_key"]:
            keys[provider] = ""
        elif "api_key" in payload and payload["api_key"] is not None:
            new_key = str(payload["api_key"]).strip()
            # Only overwrite if user entered a non-empty key (or explicitly cleared)
            if new_key and "••••" not in new_key:
                keys[provider] = new_key

        if "model" in payload and payload["model"] is not None:
            m = str(payload["model"]).strip()
            if m:
                models[provider] = m

        if "base_url" in payload and payload["base_url"] is not None:
            base_urls[provider] = str(payload["base_url"]).strip()

        temperature = current["temperature"]
        if "temperature" in payload and payload["temperature"] is not None:
            try:
                temperature = max(0.0, min(1.0, float(payload["temperature"])))
            except (TypeError, ValueError):
                pass

        stored = {
            "provider": provider,
            "temperature": temperature,
            "keys": keys,
            "models": models,
            "base_urls": base_urls,
        }
        self.db.set_setting(AI_SETTING_KEY, stored)
        return self.get_public_config()

    # --- Slide Discovery & Indexing ---
    def _find_courses_json(self) -> Optional[Path]:
        candidates = [
            self.config.courses_json,
            Path.cwd() / "data" / "courses.json",
            Path.cwd() / "pesu-notes" / "data" / "courses.json",
            Path(__file__).resolve().parent.parent / "data" / "courses.json",
            Path(__file__).resolve().parent.parent / "pesu-notes" / "data" / "courses.json",
        ]
        for c in candidates:
            if c.is_file() and c.stat().st_size > 0:
                return c
        return None

    def _resolve_slide_path(self, raw_path: str) -> Optional[Path]:
        if not raw_path:
            return None
        clean = raw_path.strip().lstrip("/").replace("\\", "/")
        if clean.lower().startswith("slides/"):
            clean = clean[7:]
        candidates = [
            self.config.slides_dir / clean,
            Path.cwd() / "slides" / clean,
            Path.cwd() / "pesu-notes" / "slides" / clean,
            Path(__file__).resolve().parent.parent / "slides" / clean,
            Path(__file__).resolve().parent.parent / "pesu-notes" / "slides" / clean,
        ]
        for cand in candidates:
            if cand.is_file():
                return cand
        return None

    def discover_slides(self, include_combined_duplicates: bool = False) -> List[Dict[str, Any]]:
        """Return structured list of all available PDF slides with metadata."""
        docs: List[Dict[str, Any]] = []
        seen_paths = set()

        courses_file = self._find_courses_json()
        if courses_file:
            try:
                with open(courses_file, "r", encoding="utf-8") as f:
                    courses_data = json.load(f)
            except Exception as e:
                logger.warning("Failed to parse courses.json for AI indexing: %s", e)
                courses_data = {}

            for sem_name, subjects in (courses_data or {}).items():
                if not isinstance(subjects, dict):
                    continue
                for subj_key, subj_obj in subjects.items():
                    if not isinstance(subj_obj, dict):
                        continue
                    subj_title = subj_obj.get("title") or subj_key
                    subj_code = subj_obj.get("code") or ""
                    for unit_name, classes in (subj_obj.get("units") or {}).items():
                        if not isinstance(classes, list):
                            continue
                        # Determine whether unit has individual lecture PDFs
                        unit_pdfs: List[Tuple[Dict[str, Any], Dict[str, Any], bool]] = []
                        has_individual = False
                        for lec in classes:
                            for f_item in (lec.get("files") or []):
                                fname = str(f_item.get("name") or f_item.get("path") or "")
                                if not fname.lower().endswith(".pdf"):
                                    continue
                                is_comb = lec.get("class_no") == 0 or is_combined_pdf(fname)
                                if not is_comb:
                                    has_individual = True
                                unit_pdfs.append((lec, f_item, is_comb))

                        for lec, f_item, is_comb in unit_pdfs:
                            if is_comb and has_individual and not include_combined_duplicates:
                                continue
                            rel_path = str(f_item.get("path") or "").replace("\\", "/")
                            abs_path = self._resolve_slide_path(rel_path)
                            if not abs_path or not abs_path.is_file():
                                continue
                            norm_key = rel_path.lower()
                            if norm_key in seen_paths:
                                continue
                            seen_paths.add(norm_key)
                            docs.append({
                                "file_path": rel_path,
                                "abs_path": abs_path,
                                "title": f_item.get("name") or lec.get("title") or abs_path.name,
                                "lecture_title": lec.get("title") or "",
                                "semester": sem_name,
                                "subject": subj_title,
                                "subject_code": subj_code,
                                "unit": unit_name,
                                "breadcrumb": f"{sem_name} / {subj_title} / {unit_name}",
                                "is_combined": is_comb,
                            })

        # Also scan slides_dir for any PDFs not listed in courses.json
        scan_roots = [self.config.slides_dir]

        for root_dir in scan_roots:
            if not root_dir.is_dir():
                continue
            for root, _, files in os.walk(root_dir):
                for fname in sorted(files):
                    if not fname.lower().endswith(".pdf"):
                        continue
                    if is_combined_pdf(fname) and not include_combined_duplicates:
                        # Skip combined if there are other PDFs in same dir
                        siblings = [x for x in files if x.lower().endswith(".pdf") and not is_combined_pdf(x)]
                        if siblings:
                            continue
                    full_p = Path(root) / fname
                    try:
                        rel = str(full_p.relative_to(root_dir)).replace("\\", "/")
                    except ValueError:
                        rel = fname
                    if rel.lower() in seen_paths:
                        continue
                    seen_paths.add(rel.lower())
                    parts = rel.split("/")
                    sem = parts[0] if len(parts) >= 2 else "General"
                    subj = parts[1] if len(parts) >= 3 else "General"
                    unit = parts[2] if len(parts) >= 4 else "Notes"
                    docs.append({
                        "file_path": rel,
                        "abs_path": full_p,
                        "title": fname,
                        "lecture_title": full_p.stem,
                        "semester": sem,
                        "subject": subj,
                        "subject_code": "",
                        "unit": unit,
                        "breadcrumb": f"{sem} / {subj} / {unit}",
                        "is_combined": is_combined_pdf(fname),
                    })

        return docs

    def _extract_pdf_pages(
        self,
        abs_path: Path,
        rel_path: str,
        preloaded: Optional[Dict[str, Any]] = None,
    ) -> List[Dict[str, Any]]:
        if PdfReader is None:
            raise RuntimeError("pypdf is not installed. Run pip install pypdf.")
        stat = abs_path.stat()
        cached = preloaded if preloaded is not None else self.db.get_cached_slide_text(rel_path)
        if cached and abs(cached["mtime"] - stat.st_mtime) < 1e-3 and cached["size"] == stat.st_size:
            return cached["pages"]

        pages: List[Dict[str, Any]] = []
        try:
            reader = PdfReader(str(abs_path))
            for idx, page in enumerate(reader.pages, 1):
                try:
                    raw_text = page.extract_text() or ""
                except Exception:
                    raw_text = ""
                cleaned = re.sub(r"[ \t]+", " ", raw_text)
                cleaned = re.sub(r"\n{3,}", "\n\n", cleaned).strip()
                if cleaned:
                    pages.append({"page": idx, "text": cleaned})
        except Exception as e:
            logger.warning("Failed to extract text from %s: %s", rel_path, e)

        self.db.save_cached_slide_text(rel_path, stat.st_mtime, stat.st_size, pages)
        return pages

    def index_all_slides(self, force_refresh: bool = False) -> Dict[str, Any]:
        if force_refresh:
            self.db.clear_slide_text_cache()
        docs = self.discover_slides(include_combined_duplicates=False)
        summary_map = {} if force_refresh else self.db.get_slide_index_summary_map()
        indexed_files = 0
        total_pages = 0
        total_chars = 0
        subjects = set()
        for doc in docs:
            rel_path = doc["file_path"]
            abs_path = doc["abs_path"]
            stat = abs_path.stat()
            meta = summary_map.get(rel_path)
            if meta and abs(meta["mtime"] - stat.st_mtime) < 1e-3 and meta["size"] == stat.st_size:
                indexed_files += 1
                total_pages += int(meta.get("page_count") or 0)
                subjects.add(doc["subject"])
                continue
            pages = self._extract_pdf_pages(abs_path, rel_path)
            indexed_files += 1
            total_pages += len(pages)
            total_chars += sum(len(p.get("text", "")) for p in pages)
            subjects.add(doc["subject"])
            # Yield briefly so Windows GUI event loop never stalls for GIL during bulk indexing
            time.sleep(0.002)
        return {
            "files_indexed": indexed_files,
            "pages_with_text": total_pages,
            "total_characters": total_chars,
            "subjects_count": len(subjects),
        }

    def get_index_stats(self) -> Dict[str, Any]:
        docs = self.discover_slides(include_combined_duplicates=False)
        summary_map = self.db.get_slide_index_summary_map()
        cached_count = 0
        total_pages = 0
        subjects = sorted({d["subject"] for d in docs})
        semesters = sorted({d["semester"] for d in docs})
        for doc in docs:
            stat = doc["abs_path"].stat()
            cached = summary_map.get(doc["file_path"])
            if cached and abs(cached["mtime"] - stat.st_mtime) < 1e-3 and cached["size"] == stat.st_size:
                cached_count += 1
                total_pages += int(cached.get("page_count") or 0)
        return {
            "total_pdfs": len(docs),
            "cached_pdfs": cached_count,
            "cached_pages": total_pages,
            "semesters": semesters,
            "subjects": subjects,
        }

    def _filter_docs(
        self,
        docs: List[Dict[str, Any]],
        scope: str,
        semester: str = "",
        subject: str = "",
        unit: str = "",
        file_path: str = "",
    ) -> List[Dict[str, Any]]:
        scope = (scope or "all").lower()
        if scope == "file" and file_path:
            target_norm = file_path.strip().lstrip("/").replace("\\", "/").lower()
            if target_norm.startswith("slides/"):
                target_norm = target_norm[7:]
            matched = [d for d in docs if d["file_path"].lower() == target_norm]
            if matched:
                return matched
            # Maybe user currently has a [Combined] PDF open
            all_docs = self.discover_slides(include_combined_duplicates=True)
            return [d for d in all_docs if d["file_path"].lower() == target_norm]

        filtered = docs
        if scope in ("semester", "subject", "unit") and semester:
            filtered = [d for d in filtered if d["semester"].lower() == semester.strip().lower()]
        if scope in ("subject", "unit") and subject:
            s_low = subject.strip().lower()
            filtered = [
                d for d in filtered
                if s_low in d["subject"].lower() or s_low == d["subject_code"].lower()
            ]
        if scope == "unit" and unit:
            u_low = unit.strip().lower()
            filtered = [d for d in filtered if u_low in d["unit"].lower()]
        return filtered

    def _select_relevant_context(
        self,
        question: str,
        docs: List[Dict[str, Any]],
        max_chars: int = 48000,
        current_file_path: str = "",
        current_page: Optional[int] = None,
    ) -> Tuple[str, List[Dict[str, Any]]]:
        cur_norm = (current_file_path or "").strip().lstrip("/").replace("\\", "/").lower()
        if cur_norm.startswith("slides/"):
            cur_norm = cur_norm[7:]
        try:
            cur_page_int = max(1, int(current_page)) if current_page else None
        except (TypeError, ValueError):
            cur_page_int = None

        cached_batch = self.db.get_cached_slide_texts_by_paths([d["file_path"] for d in docs])
        doc_pages: List[Tuple[Dict[str, Any], List[Dict[str, Any]]]] = []
        total_chars = 0
        for doc in docs:
            pages = self._extract_pdf_pages(
                doc["abs_path"],
                doc["file_path"],
                preloaded=cached_batch.get(doc["file_path"]),
            )
            if not pages and cur_page_int and doc["file_path"].lower() == cur_norm:
                pages = [{
                    "page": cur_page_int,
                    "text": "(This slide page contains visual/diagram content with little or no embedded text.)",
                }]
            if pages:
                doc_pages.append((doc, pages))
                total_chars += sum(len(p["text"]) for p in pages)

        if not doc_pages:
            return "", []

        sources: List[Dict[str, Any]] = []
        chunks: List[str] = []
        seen_priority: set = set()

        def _prepend_current_page_context(budget_chars: int) -> int:
            used = 0
            if not cur_page_int:
                return 0
            for doc, pages in doc_pages:
                if doc["file_path"].lower() != cur_norm and not (len(doc_pages) == 1 and not cur_norm):
                    continue
                target_pages = {cur_page_int, cur_page_int - 1, cur_page_int + 1}
                # Sort exact viewed page first, then neighboring pages
                ordered = sorted(
                    [p for p in pages if p["page"] in target_pages],
                    key=lambda p: (0 if p["page"] == cur_page_int else 1, p["page"]),
                )
                for p in ordered:
                    is_active = p["page"] == cur_page_int
                    tag = "CURRENTLY VIEWED SLIDE PAGE" if is_active else "ADJACENT SLIDE PAGE"
                    block = (
                        f"[{tag}: {doc['title']} | path={doc['file_path']} | Page {p['page']} | {doc['breadcrumb']}]\n"
                        f"{p['text'][:4000]}"
                    )
                    if used + len(block) > budget_chars and not is_active:
                        continue
                    seen_priority.add((doc["file_path"], p["page"]))
                    chunks.append(block)
                    used += len(block) + 10
                    sources.append({
                        "file_path": doc["file_path"],
                        "title": doc["title"],
                        "breadcrumb": doc["breadcrumb"],
                        "page": p["page"],
                        "is_current_page": is_active,
                        "snippet": p["text"][:180].replace("\n", " "),
                    })
                if not any(fp == doc["file_path"] and pg == cur_page_int for fp, pg in seen_priority):
                    block = (
                        f"[CURRENTLY VIEWED SLIDE PAGE: {doc['title']} | path={doc['file_path']} | Page {cur_page_int} | {doc['breadcrumb']}]\n"
                        "(This slide page contains visual/diagram content with minimal extractable text — inspect the attached slide image directly.)"
                    )
                    seen_priority.add((doc["file_path"], cur_page_int))
                    chunks.insert(0, block)
                    used += len(block) + 10
                    sources.insert(0, {
                        "file_path": doc["file_path"],
                        "title": doc["title"],
                        "breadcrumb": doc["breadcrumb"],
                        "page": cur_page_int,
                        "is_current_page": True,
                        "snippet": "Currently viewed slide page",
                    })
                break
            return used

        priority_used = _prepend_current_page_context(max_chars // 3)

        # Include student pinned pages & sticky notes for scoped slides
        try:
            scoped_paths = {d["file_path"].lower(): d for d in docs}
            sticky_notes = [
                n for n in self.db.get_page_notes()
                if (n.get("file_path") or "").lower() in scoped_paths and (n.get("note_text") or n.get("pinned"))
            ]
            if sticky_notes:
                note_lines = ["STUDENT PINNED PAGES & STICKY NOTES:"]
                for n in sticky_notes[:25]:
                    doc_ref = scoped_paths.get((n.get("file_path") or "").lower(), {})
                    title_lbl = doc_ref.get("title") or n.get("title") or n.get("file_path")
                    pin_lbl = " [PINNED]" if n.get("pinned") else ""
                    txt_lbl = (n.get("note_text") or "").strip() or "(Pinned important slide page)"
                    note_lines.append(f"- [{title_lbl} | Page {n.get('page_number', 1)}]{pin_lbl}: {txt_lbl}")
                notes_block = "\n".join(note_lines)
                chunks.append(notes_block)
                priority_used += len(notes_block) + 10
        except Exception:
            pass

        # Case 1: Fits completely inside context budget -> send everything!
        if total_chars + priority_used <= max_chars:
            for doc, pages in doc_pages:
                for p in pages:
                    if (doc["file_path"], p["page"]) in seen_priority:
                        continue
                    header = f"[SOURCE: {doc['title']} | path={doc['file_path']} | Page {p['page']} | {doc['breadcrumb']}]"
                    chunks.append(f"{header}\n{p['text']}")
                    sources.append({
                        "file_path": doc["file_path"],
                        "title": doc["title"],
                        "breadcrumb": doc["breadcrumb"],
                        "page": p["page"],
                        "snippet": p["text"][:180].replace("\n", " "),
                    })
            return "\n\n---\n\n".join(chunks), sources[:30]

        # Case 2: Large slide library -> rank pages via BM25-inspired keyword + metadata scoring
        q_tokens = tokenize(question)
        q_lower = (question or "").lower()
        is_overview = (
            len(q_tokens) <= 1
            or any(w in q_lower for w in ("all slides", "overview", "summarize all", "topics covered", "syllabus", "list of"))
        )

        # Build document frequency across all pages for IDF weighting
        all_page_entries: List[Tuple[Dict[str, Any], Dict[str, Any], Counter, str]] = []
        df: Counter = Counter()
        for doc, pages in doc_pages:
            meta_str = f"{doc['subject']} {doc['subject_code']} {doc['unit']} {doc['title']} {doc['lecture_title']}".lower()
            for p in pages:
                txt = p["text"]
                low = txt.lower()
                toks = tokenize(txt)
                tf = Counter(toks)
                for unique_t in set(tf.keys()):
                    df[unique_t] += 1
                all_page_entries.append((doc, p, tf, meta_str + "\n" + low))

        num_pages = max(1, len(all_page_entries))
        scored: List[Tuple[float, Dict[str, Any], Dict[str, Any]]] = []

        for doc, p, tf, searchable in all_page_entries:
            score = 0.0
            meta_str = f"{doc['subject']} {doc['subject_code']} {doc['unit']} {doc['title']} {doc['lecture_title']}".lower()
            for tok in q_tokens:
                count = tf.get(tok, 0)
                if count > 0:
                    idf = math.log(1.0 + (num_pages / (1.0 + df.get(tok, 0))))
                    score += (1.0 + math.log(count)) * idf
                if tok in meta_str:
                    score += 2.5

            # Exact multi-word phrase boost
            if len(q_tokens) >= 2:
                phrase = " ".join(q_tokens[:3])
                if phrase in searchable:
                    score += 8.0

            # Slight preference for early pages when overview is requested
            if is_overview and p["page"] <= 2:
                score += 1.5

            if score > 0 or is_overview:
                scored.append((score, doc, p))

        scored.sort(key=lambda item: (item[0], -item[2]["page"]), reverse=True)

        # Build catalog summary so the AI always knows every available subject/unit/slide
        catalog_lines = ["AVAILABLE SLIDES CATALOG:"]
        grouped: Dict[str, List[str]] = {}
        for doc, pages in doc_pages:
            key = f"{doc['semester']} > {doc['subject']} > {doc['unit']}"
            grouped.setdefault(key, []).append(f"{doc['title']} ({len(pages)}p)")
        for group_key, files_desc in list(grouped.items())[:80]:
            catalog_lines.append(f"- {group_key}: {', '.join(files_desc[:12])}" + (" ..." if len(files_desc) > 12 else ""))
        catalog_block = "\n".join(catalog_lines)
        chunks.append(catalog_block)
        used_chars = priority_used + len(catalog_block)

        # Select diverse top pages (cap 4 pages per PDF unless only a few PDFs matched)
        per_file_count: Counter = Counter()
        selected_pairs: List[Tuple[Dict[str, Any], Dict[str, Any]]] = []
        max_per_file = 6 if len(doc_pages) <= 8 else 3

        for _, doc, p in scored:
            if (doc["file_path"], p["page"]) in seen_priority:
                continue
            if per_file_count[doc["file_path"]] >= max_per_file:
                continue
            page_block = f"[SOURCE: {doc['title']} | path={doc['file_path']} | Page {p['page']} | {doc['breadcrumb']}]\n{p['text'][:3500]}"
            if used_chars + len(page_block) + 10 > max_chars:
                if len(selected_pairs) >= 5:
                    break
                continue
            per_file_count[doc["file_path"]] += 1
            used_chars += len(page_block) + 10
            selected_pairs.append((doc, p))
            chunks.append(page_block)
            sources.append({
                "file_path": doc["file_path"],
                "title": doc["title"],
                "breadcrumb": doc["breadcrumb"],
                "page": p["page"],
                "snippet": p["text"][:180].replace("\n", " "),
            })

        return "\n\n---\n\n".join(chunks), sources

    # --- Provider Calls ---
    def _call_provider(
        self,
        provider: str,
        model: str,
        api_key: str,
        base_url: str,
        system_prompt: str,
        messages: List[Dict[str, str]],
        temperature: float = 0.3,
        max_tokens: int = 2048,
        image_b64: Optional[str] = None,
        image_mime: str = "image/png",
    ) -> str:
        provider = provider.lower().strip()
        if provider not in PROVIDERS_META:
            raise ValueError(f"Unknown provider '{provider}'")

        if provider != "custom" and not api_key:
            raise ValueError(f"No API key configured for {PROVIDERS_META[provider]['label']}. Please add your API key in Settings.")

        last_user_idx = -1
        for idx in range(len(messages) - 1, -1, -1):
            if messages[idx].get("role") != "assistant":
                last_user_idx = idx
                break

        if provider == "gemini":
            clean_model = model or PROVIDERS_META["gemini"]["default_model"]
            if clean_model.startswith("models/"):
                clean_model = clean_model[7:]
            url = f"https://generativelanguage.googleapis.com/v1beta/models/{clean_model}:generateContent"
            contents = []
            for idx, m in enumerate(messages):
                role = "model" if m["role"] == "assistant" else "user"
                parts: List[Dict[str, Any]] = [{"text": m["content"]}]
                if image_b64 and idx == last_user_idx:
                    parts.append({"inline_data": {"mime_type": image_mime, "data": image_b64}})
                contents.append({"role": role, "parts": parts})
            body = {
                "system_instruction": {"parts": [{"text": system_prompt}]},
                "contents": contents,
                "generationConfig": {
                    "temperature": temperature,
                    "maxOutputTokens": max_tokens,
                },
            }
            resp = requests.post(
                url,
                headers={"Content-Type": "application/json", "x-goog-api-key": api_key},
                json=body,
                timeout=90,
            )
            return self._parse_gemini_response(resp)

        if provider == "claude":
            clean_model = model or PROVIDERS_META["claude"]["default_model"]
            url = "https://api.anthropic.com/v1/messages"
            claude_msgs = []
            for idx, m in enumerate(messages):
                role = "assistant" if m["role"] == "assistant" else "user"
                if image_b64 and idx == last_user_idx:
                    content: Any = [
                        {
                            "type": "image",
                            "source": {"type": "base64", "media_type": image_mime, "data": image_b64},
                        },
                        {"type": "text", "text": m["content"]},
                    ]
                else:
                    content = m["content"]
                claude_msgs.append({"role": role, "content": content})
            body = {
                "model": clean_model,
                "max_tokens": max_tokens,
                "temperature": temperature,
                "system": system_prompt,
                "messages": claude_msgs,
            }
            resp = requests.post(
                url,
                headers={
                    "x-api-key": api_key,
                    "anthropic-version": "2023-06-01",
                    "content-type": "application/json",
                },
                json=body,
                timeout=90,
            )
            return self._parse_claude_response(resp)

        # OpenAI or Custom OpenAI-compatible
        clean_model = model or PROVIDERS_META[provider]["default_model"]
        if provider == "openai":
            endpoint = "https://api.openai.com/v1/chat/completions"
        else:
            raw_base = (base_url or PROVIDERS_META["custom"]["default_base_url"]).rstrip("/")
            if raw_base.endswith("/chat/completions"):
                endpoint = raw_base
            else:
                endpoint = f"{raw_base}/chat/completions"

        headers = {"Content-Type": "application/json"}
        if api_key:
            headers["Authorization"] = f"Bearer {api_key}"

        def _build_oai_body(attach_image: bool) -> Dict[str, Any]:
            oai_msgs: List[Dict[str, Any]] = [{"role": "system", "content": system_prompt}]
            for idx, m in enumerate(messages):
                role = "assistant" if m["role"] == "assistant" else "user"
                if attach_image and image_b64 and idx == last_user_idx:
                    content: Any = [
                        {"type": "text", "text": m["content"]},
                        {"type": "image_url", "image_url": {"url": f"data:{image_mime};base64,{image_b64}"}},
                    ]
                else:
                    content = m["content"]
                oai_msgs.append({"role": role, "content": content})
            b: Dict[str, Any] = {
                "model": clean_model,
                "messages": oai_msgs,
            }
            # Reasoning models (o1/o3/o4) reject temperature
            if not re.match(r"^(o1|o3|o4)\b", clean_model.lower()):
                b["temperature"] = temperature
            return b

        resp = requests.post(endpoint, headers=headers, json=_build_oai_body(bool(image_b64)), timeout=90)
        if provider == "custom" and image_b64 and resp.status_code >= 400:
            # Automatic fallback to text-only if local/custom model does not support vision
            resp = requests.post(endpoint, headers=headers, json=_build_oai_body(False), timeout=90)
        return self._parse_openai_response(resp)

    @staticmethod
    def _raise_api_error(resp: requests.Response, provider_label: str) -> None:
        detail = ""
        try:
            err_json = resp.json()
            if isinstance(err_json, dict):
                err_obj = err_json.get("error")
                if isinstance(err_obj, dict):
                    detail = err_obj.get("message") or json.dumps(err_obj)
                elif isinstance(err_obj, str):
                    detail = err_obj
                elif err_json.get("message"):
                    detail = err_json["message"]
        except Exception:
            detail = (resp.text or "")[:300]
        if resp.status_code in (401, 403):
            raise PermissionError(f"{provider_label} authentication failed ({resp.status_code}): {detail or 'Invalid API key.'}")
        if resp.status_code == 429:
            raise RuntimeError(f"{provider_label} rate limit or quota exceeded (429): {detail or 'Try again shortly.'}")
        raise RuntimeError(f"{provider_label} error ({resp.status_code}): {detail or 'Request failed.'}")

    def _parse_gemini_response(self, resp: requests.Response) -> str:
        if resp.status_code >= 400:
            self._raise_api_error(resp, "Gemini")
        data = resp.json()
        candidates = data.get("candidates") or []
        if not candidates:
            feedback = data.get("promptFeedback", {})
            raise RuntimeError(f"Gemini returned no answer. Feedback: {feedback}")
        parts = (candidates[0].get("content") or {}).get("parts") or []
        text = "\n".join(p.get("text", "") for p in parts if p.get("text")).strip()
        if not text:
            raise RuntimeError("Gemini returned an empty response.")
        return text

    def _parse_claude_response(self, resp: requests.Response) -> str:
        if resp.status_code >= 400:
            self._raise_api_error(resp, "Claude")
        data = resp.json()
        blocks = data.get("content") or []
        text = "\n".join(b.get("text", "") for b in blocks if b.get("type") == "text" and b.get("text")).strip()
        if not text:
            raise RuntimeError("Claude returned an empty response.")
        return text

    def _parse_openai_response(self, resp: requests.Response) -> str:
        if resp.status_code >= 400:
            self._raise_api_error(resp, "AI Provider")
        data = resp.json()
        choices = data.get("choices") or []
        if not choices:
            raise RuntimeError("AI provider returned no choices.")
        msg = choices[0].get("message") or {}
        text = (msg.get("content") or "").strip()
        if not text:
            raise RuntimeError("AI provider returned an empty response.")
        return text

    # --- Public Operations ---
    def list_available_models(self, overrides: Optional[Dict[str, Any]] = None) -> List[str]:
        """Query the configured provider's live models endpoint to discover all available models."""
        cfg = self._load_raw_config()
        ov = overrides or {}
        provider = (ov.get("provider") or cfg["provider"]).strip().lower()
        raw_key = ov.get("api_key")
        if raw_key and "••••" not in str(raw_key):
            api_key = str(raw_key).strip()
        else:
            api_key = (cfg["keys"].get(provider) or "").strip()
        base_url = (ov.get("base_url") or cfg["base_urls"].get(provider) or PROVIDERS_META.get(provider, {}).get("default_base_url", "")).strip()

        if provider != "custom" and not api_key:
            raise ValueError(f"Enter an API key for {PROVIDERS_META.get(provider, {}).get('label', provider)} first.")

        if provider == "gemini":
            resp = requests.get(
                "https://generativelanguage.googleapis.com/v1beta/models",
                params={"key": api_key, "pageSize": 100},
                timeout=20,
            )
            if resp.status_code >= 400:
                self._raise_api_error(resp, "Gemini")
            data = resp.json()
            models = []
            for m in data.get("models") or []:
                methods = m.get("supportedGenerationMethods") or []
                if "generateContent" not in methods:
                    continue
                name = str(m.get("name") or "")
                if name.startswith("models/"):
                    name = name[7:]
                if name:
                    models.append(name)
            return sorted(set(models), reverse=True)

        if provider == "claude":
            resp = requests.get(
                "https://api.anthropic.com/v1/models",
                headers={"x-api-key": api_key, "anthropic-version": "2023-06-01"},
                timeout=20,
            )
            if resp.status_code >= 400:
                self._raise_api_error(resp, "Claude")
            data = resp.json()
            return [m["id"] for m in (data.get("data") or []) if m.get("id")]

        # OpenAI or Custom OpenAI-compatible
        if provider == "openai":
            url = "https://api.openai.com/v1/models"
        else:
            clean = (base_url or PROVIDERS_META["custom"]["default_base_url"]).rstrip("/")
            if clean.endswith("/chat/completions"):
                clean = clean[:-len("/chat/completions")]
            url = f"{clean}/models"
        headers = {"Authorization": f"Bearer {api_key}"} if api_key else {}
        resp = requests.get(url, headers=headers, timeout=20)
        if resp.status_code >= 400:
            self._raise_api_error(resp, "AI Provider")
        data = resp.json()
        models = [m["id"] for m in (data.get("data") or []) if m.get("id")]
        return sorted(set(models))

    def test_connection(self, overrides: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
        cfg = self._load_raw_config()
        ov = overrides or {}
        provider = (ov.get("provider") or cfg["provider"]).strip().lower()
        model = (ov.get("model") or cfg["models"].get(provider) or PROVIDERS_META.get(provider, {}).get("default_model", "")).strip()
        raw_key = ov.get("api_key")
        if raw_key and "••••" not in str(raw_key):
            api_key = str(raw_key).strip()
        else:
            api_key = (cfg["keys"].get(provider) or "").strip()
        base_url = (ov.get("base_url") or cfg["base_urls"].get(provider) or PROVIDERS_META.get(provider, {}).get("default_base_url", "")).strip()

        reply = self._call_provider(
            provider=provider,
            model=model,
            api_key=api_key,
            base_url=base_url,
            system_prompt="You are a concise test assistant.",
            messages=[{"role": "user", "content": "Reply with exactly: OK"}],
            temperature=0.0,
            max_tokens=32,
        )
        return {
            "ok": True,
            "provider": provider,
            "model": model,
            "reply": reply,
            "message": f"Connected to {PROVIDERS_META[provider]['label']} ({model}) successfully.",
        }

    # --- Visual Aids: Slide Snapshots, Concept Web Diagrams & Image Generation ---
    def _media_dir(self, sub: str) -> Path:
        base = self.config.data_dir / "ai_media" / sub
        base.mkdir(parents=True, exist_ok=True)
        return base

    def render_slide_page_png(self, rel_path: str, page_num: int = 1, max_dim: int = 1280) -> Optional[bytes]:
        """Render a PDF lecture slide page into PNG bytes (macOS Quartz, cached on disk)."""
        abs_path = self._resolve_slide_path(rel_path)
        if not abs_path or not abs_path.is_file():
            return None
        safe_page = max(1, int(page_num or 1))
        stat = abs_path.stat()
        cache_key = hashlib.sha256(f"{rel_path}:{safe_page}:{stat.st_mtime}:{max_dim}".encode()).hexdigest()[:24]
        cache_path = self._media_dir("slides") / f"{cache_key}.png"
        if cache_path.is_file():
            return cache_path.read_bytes()

        try:
            from Foundation import NSURL
            import Quartz
            import AppKit

            ns_url = NSURL.fileURLWithPath_(str(abs_path))
            pdf_doc = Quartz.PDFDocument.alloc().initWithURL_(ns_url)
            if pdf_doc is None:
                return None
            count = int(pdf_doc.pageCount())
            if count <= 0:
                return None
            idx = min(max(0, safe_page - 1), count - 1)
            page = pdf_doc.pageAtIndex_(idx)
            if page is None:
                return None
            thumb = page.thumbnailOfSize_forBox_(Quartz.NSMakeSize(max_dim, max_dim), Quartz.kPDFDisplayBoxMediaBox)
            if thumb is None:
                return None
            tiff = thumb.TIFFRepresentation()
            if tiff is None:
                return None
            rep = AppKit.NSBitmapImageRep.imageRepWithData_(tiff)
            if rep is None:
                return None
            png_data = rep.representationUsingType_properties_(AppKit.NSBitmapImageFileTypePNG, {})
            if png_data is None:
                return None
            raw_bytes = bytes(png_data)
            cache_path.write_bytes(raw_bytes)
            return raw_bytes
        except Exception as e:
            logger.debug("Quartz PDF page render unavailable for %s p.%s: %s", rel_path, safe_page, e)
            return None

    def search_concept_images(self, query: str, max_results: int = 1) -> List[Dict[str, str]]:
        """Fetch verified educational concept diagrams via Wikipedia PageImages & Wikimedia Commons."""
        q = (query or "").strip()
        if not q:
            return []
        headers = {"User-Agent": "BetterPESUAcad/1.0 (academic-study-assistant)"}
        results: List[Dict[str, str]] = []
        seen_urls = set()

        # 1. Wikipedia Search + PageImages (clean encyclopedia concept diagrams)
        try:
            r = requests.get(
                "https://en.wikipedia.org/w/api.php",
                params={
                    "action": "query",
                    "generator": "search",
                    "gsrsearch": q,
                    "gsrlimit": 3,
                    "prop": "pageimages",
                    "pithumbsize": 900,
                    "format": "json",
                },
                headers=headers,
                timeout=8,
            )
            if r.status_code == 200:
                pages = (r.json().get("query") or {}).get("pages") or {}
                for page in sorted(pages.values(), key=lambda x: x.get("index", 99)):
                    src = ((page.get("thumbnail") or {}).get("source") or "").strip()
                    if src and src not in seen_urls and not src.lower().endswith(".pdf.jpg"):
                        seen_urls.add(src)
                        results.append({
                            "kind": "web",
                            "url": src,
                            "caption": page.get("title") or q,
                            "source_label": "Wikipedia",
                        })
                        if len(results) >= max_results:
                            return results
        except Exception as e:
            logger.debug("Wikipedia image search failed for %s: %s", q, e)

        # 2. Wikimedia Commons diagram files (PNG/JPG/SVG-rendered PNG)
        try:
            r2 = requests.get(
                "https://commons.wikimedia.org/w/api.php",
                params={
                    "action": "query",
                    "generator": "search",
                    "gsrsearch": q,
                    "gsrnamespace": 6,
                    "gsrlimit": 5,
                    "prop": "imageinfo",
                    "iiprop": "url|mime|thumburl",
                    "iiurlwidth": 900,
                    "format": "json",
                },
                headers=headers,
                timeout=8,
            )
            if r2.status_code == 200:
                pages2 = (r2.json().get("query") or {}).get("pages") or {}
                for page in sorted(pages2.values(), key=lambda x: x.get("index", 99)):
                    ii = ((page.get("imageinfo") or [{}])[0]) or {}
                    mime = (ii.get("mime") or "").lower()
                    if mime not in ("image/png", "image/jpeg", "image/svg+xml", "image/webp"):
                        continue
                    src = (ii.get("thumburl") or ii.get("url") or "").strip()
                    if src and src not in seen_urls:
                        seen_urls.add(src)
                        clean_title = str(page.get("title") or q).replace("File:", "").rsplit(".", 1)[0]
                        results.append({
                            "kind": "web",
                            "url": src,
                            "caption": clean_title,
                            "source_label": "Wikimedia Commons",
                        })
                        if len(results) >= max_results:
                            return results
        except Exception as e:
            logger.debug("Wikimedia Commons search failed for %s: %s", q, e)

        return results

    def generate_concept_image(
        self,
        prompt: str,
        overrides: Optional[Dict[str, Any]] = None,
    ) -> Optional[Dict[str, str]]:
        """Generate an educational diagram/image when requested or strictly necessary."""
        p_text = (prompt or "").strip()
        if not p_text:
            return None
        cfg = self._load_raw_config()
        ov = overrides or {}
        prov = (ov.get("provider") or cfg["provider"]).strip().lower()
        keys = dict(cfg["keys"])
        raw_ov_key = ov.get("api_key")
        if raw_ov_key and "••••" not in str(raw_ov_key):
            keys[prov] = str(raw_ov_key).strip()

        gem_key = (keys.get("gemini") or "").strip()
        oai_key = (keys.get("openai") or "").strip()

        img_bytes: Optional[bytes] = None

        # Prefer Gemini native image generation if a Gemini key is available (and provider is Gemini or OpenAI missing)
        if gem_key and (prov == "gemini" or not oai_key):
            for img_model in ("gemini-2.5-flash-image", "gemini-2.0-flash-exp-image-generation"):
                try:
                    resp = requests.post(
                        f"https://generativelanguage.googleapis.com/v1beta/models/{img_model}:generateContent",
                        headers={"Content-Type": "application/json", "x-goog-api-key": gem_key},
                        json={
                            "contents": [{"parts": [{"text": f"Create a clean, clear educational diagram or illustration for a university student: {p_text}"}]}],
                            "generationConfig": {"responseModalities": ["IMAGE", "TEXT"]},
                        },
                        timeout=60,
                    )
                    if resp.status_code == 200:
                        cands = resp.json().get("candidates") or []
                        parts = ((cands[0].get("content") or {}).get("parts") or []) if cands else []
                        for part in parts:
                            inline = part.get("inlineData") or part.get("inline_data")
                            if inline and inline.get("data"):
                                img_bytes = base64.b64decode(inline["data"])
                                break
                        if img_bytes:
                            break
                except Exception as e:
                    logger.debug("Gemini image generation (%s) error: %s", img_model, e)

        if not img_bytes and oai_key:
            for oai_img_model in ("gpt-image-1", "dall-e-3"):
                try:
                    body: Dict[str, Any] = {
                        "model": oai_img_model,
                        "prompt": f"Clean, accurate educational diagram for a computer science / engineering lecture: {p_text}",
                        "size": "1024x1024",
                    }
                    if oai_img_model == "dall-e-3":
                        body["response_format"] = "b64_json"
                    resp = requests.post(
                        "https://api.openai.com/v1/images/generations",
                        headers={"Authorization": f"Bearer {oai_key}", "Content-Type": "application/json"},
                        json=body,
                        timeout=60,
                    )
                    if resp.status_code == 200:
                        items = resp.json().get("data") or []
                        if items and items[0].get("b64_json"):
                            img_bytes = base64.b64decode(items[0]["b64_json"])
                            break
                        elif items and items[0].get("url"):
                            img_r = requests.get(items[0]["url"], timeout=20)
                            if img_r.status_code == 200:
                                img_bytes = img_r.content
                                break
                except Exception as e:
                    logger.debug("OpenAI image generation (%s) error: %s", oai_img_model, e)

        if not img_bytes:
            return None

        fname = f"gen_{hashlib.sha256(os.urandom(16)).hexdigest()[:16]}.png"
        out_path = self._media_dir("generated") / fname
        out_path.write_bytes(img_bytes)
        return {
            "kind": "generated",
            "url": f"/api/ai/media/generated/{fname}",
            "caption": p_text[:120],
            "source_label": "Generated Diagram",
        }

    def _resolve_answer_visuals(
        self,
        raw_answer: str,
        scoped_docs: List[Dict[str, Any]],
        overrides: Optional[Dict[str, Any]] = None,
    ) -> Tuple[str, List[Dict[str, Any]]]:
        """Extract [[SLIDE_IMAGE: ...]] directives and strip any leftover image tags (no web/generated images)."""
        visuals: List[Dict[str, Any]] = []
        valid_paths = {d["file_path"]: d for d in scoped_docs}
        # Non-greedy match up to `]]` so brackets like `[Combined]` inside file paths never truncate early
        tag_pattern = re.compile(r"\[\[(SLIDE_IMAGE|WEB_IMAGE|GENERATE_IMAGE)\s*:\s*(.*?)\]\]", re.IGNORECASE | re.DOTALL)

        def _parse_kv(raw_inner: str) -> Tuple[str, int, str]:
            parts = [seg.strip() for seg in raw_inner.split("|")]
            main_arg = parts[0] if parts else ""
            page_val = 1
            caption_val = ""
            for extra in parts[1:]:
                low = extra.lower()
                if low.startswith("page="):
                    try:
                        page_val = max(1, int(re.sub(r"[^0-9]", "", extra.split("=", 1)[1]) or "1"))
                    except ValueError:
                        page_val = 1
                elif low.startswith("caption="):
                    caption_val = extra.split("=", 1)[1].strip()
                elif not caption_val:
                    caption_val = extra
            return main_arg, page_val, caption_val

        seen_keys = set()
        for match in tag_pattern.finditer(raw_answer):
            if len(visuals) >= 4:
                break
            kind = match.group(1).upper()
            if kind != "SLIDE_IMAGE":
                # Only slide images are permitted; strip WEB_IMAGE / GENERATE_IMAGE silently
                continue
            arg, page_num, caption = _parse_kv(match.group(2))
            if not arg:
                continue

            matched_doc = valid_paths.get(arg)
            if not matched_doc:
                arg_low = arg.lower()
                for p_key, d in valid_paths.items():
                    if p_key.lower().endswith(arg_low) or d["title"].lower() == arg_low:
                        matched_doc = d
                        break
            if matched_doc:
                rel = matched_doc["file_path"]
                dedup = f"slide:{rel}:{page_num}"
                if dedup not in seen_keys:
                    seen_keys.add(dedup)
                    q_path = urllib.parse.quote(rel, safe="")
                    visuals.append({
                        "kind": "slide",
                        "url": f"/api/ai/slide-image?path={q_path}&page={page_num}",
                        "file_path": rel,
                        "title": matched_doc["title"],
                        "breadcrumb": matched_doc["breadcrumb"],
                        "page": page_num,
                        "caption": caption or f"{matched_doc['title']} · Page {page_num}",
                        "source_label": f"Slide p.{page_num}",
                    })

        clean_text = tag_pattern.sub("", raw_answer)
        clean_text = re.sub(r"\n{3,}", "\n\n", clean_text).strip()
        return clean_text, visuals

    def _resolve_answer_actions(self, raw_answer: str) -> Tuple[str, List[Dict[str, Any]]]:
        """Parse [[ADD_ASSIGNMENT: ...]] action tags, persist them in DB, and strip tags."""
        action_pattern = re.compile(r"\[\[ADD_ASSIGNMENT\s*:\s*(.*?)\]\]", re.IGNORECASE | re.DOTALL)
        matches = list(action_pattern.finditer(raw_answer))
        if not matches:
            return raw_answer, []

        from backend.academic.planner import AcademicPlanner
        planner = AcademicPlanner(self.db)
        actions: List[Dict[str, Any]] = []
        default_due = (datetime.now() + timedelta(days=3)).strftime("%Y-%m-%d")

        for match in matches:
            body = match.group(1).strip()
            fields: Dict[str, str] = {}
            for part in body.split("|"):
                part = part.strip()
                if not part:
                    continue
                if "=" in part:
                    k, v = part.split("=", 1)
                    fields[k.strip().lower()] = v.strip()
                elif "title" not in fields:
                    fields["title"] = part

            title = fields.get("title", "").strip()
            if not title:
                continue
            subject = fields.get("subject", "").strip() or "General"
            raw_due = fields.get("due_date") or fields.get("due") or ""
            due_date = default_due
            if re.match(r"^\d{4}-\d{2}-\d{2}$", raw_due):
                due_date = raw_due
            elif raw_due:
                for fmt in ("%d-%m-%Y", "%d/%m/%Y", "%Y/%m/%d", "%b %d %Y", "%B %d %Y"):
                    try:
                        due_date = datetime.strptime(raw_due, fmt).strftime("%Y-%m-%d")
                        break
                    except ValueError:
                        continue

            priority = (fields.get("priority") or "medium").lower().strip()
            if priority not in ("low", "medium", "high"):
                priority = "medium"
            notes = fields.get("notes", "").strip()

            created = planner.create_assignment(
                title=title,
                subject=subject,
                due_date=due_date,
                priority=priority,
                notes=notes,
            )
            actions.append({"type": "add_assignment", "assignment": created})

        clean_text = action_pattern.sub("", raw_answer)
        clean_text = re.sub(r"\n{3,}", "\n\n", clean_text).strip()
        return clean_text, actions

    def transcribe_audio(
        self,
        audio_b64: str,
        mime_type: str = "audio/webm",
        overrides: Optional[Dict[str, Any]] = None,
    ) -> str:
        """Transcribe recorded voice audio via configured/saved Gemini or OpenAI-compatible provider."""
        raw_b64 = (audio_b64 or "").strip()
        if "," in raw_b64 and raw_b64.startswith("data:"):
            raw_b64 = raw_b64.split(",", 1)[1]
        if not raw_b64:
            raise ValueError("Missing recorded audio data.")

        cfg = self._load_raw_config()
        ov = overrides or {}
        pref_provider = (ov.get("provider") or cfg["provider"]).strip().lower()
        pref_key = (ov.get("api_key") or "").strip()
        if "••••" in pref_key:
            pref_key = ""

        # Choose a provider that supports audio transcription (Gemini or OpenAI / Whisper-compatible)
        gemini_key = (pref_key if pref_provider == "gemini" else "") or (cfg["keys"].get("gemini") or "").strip()
        openai_key = (pref_key if pref_provider == "openai" else "") or (cfg["keys"].get("openai") or "").strip()
        custom_url = (ov.get("base_url") or cfg["base_urls"].get("custom") or "").strip()
        custom_key = (pref_key if pref_provider == "custom" else "") or (cfg["keys"].get("custom") or "").strip()

        clean_mime = (mime_type or "audio/webm").split(";")[0].strip() or "audio/webm"

        if (pref_provider == "gemini" and gemini_key) or (pref_provider not in ("openai", "custom") and gemini_key):
            model = (
                (ov.get("model") if pref_provider == "gemini" else "")
                or cfg["models"].get("gemini")
                or PROVIDERS_META["gemini"]["default_model"]
            ).strip()
            if model.startswith("models/"):
                model = model[7:]
            url = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent"
            body = {
                "contents": [{
                    "role": "user",
                    "parts": [
                        {"text": "Transcribe the spoken speech in this audio accurately into plain text. Return ONLY the verbatim transcript without quotes or commentary."},
                        {"inline_data": {"mime_type": clean_mime, "data": raw_b64}},
                    ],
                }],
                "generationConfig": {"temperature": 0.0, "maxOutputTokens": 512},
            }
            resp = requests.post(
                url,
                headers={"Content-Type": "application/json", "x-goog-api-key": gemini_key},
                json=body,
                timeout=45,
            )
            return self._parse_gemini_response(resp).strip()

        if openai_key or (pref_provider == "custom" and custom_url and "groq.com" in custom_url.lower() and custom_key):
            audio_bytes = base64.b64decode(raw_b64)
            ext = "m4a" if "mp4" in clean_mime or "m4a" in clean_mime else ("wav" if "wav" in clean_mime else "webm")
            if openai_key and pref_provider != "custom":
                endpoint = "https://api.openai.com/v1/audio/transcriptions"
                key = openai_key
                model = "whisper-1"
            else:
                raw_base = custom_url.rstrip("/")
                endpoint = f"{raw_base}/audio/transcriptions" if not raw_base.endswith("/audio/transcriptions") else raw_base
                key = custom_key
                model = "whisper-large-v3-turbo"
            resp = requests.post(
                endpoint,
                headers={"Authorization": f"Bearer {key}"},
                files={"file": (f"voice.{ext}", audio_bytes, clean_mime)},
                data={"model": model},
                timeout=45,
            )
            if resp.status_code >= 400:
                try:
                    msg = resp.json().get("error", {}).get("message") or resp.text
                except Exception:
                    msg = resp.text
                raise ValueError(f"Audio transcription error ({resp.status_code}): {msg[:300]}")
            return str(resp.json().get("text") or "").strip()

        if gemini_key:
            # Final fallback if active was OpenAI/Custom without key but Gemini key exists
            return self.transcribe_audio(raw_b64, mime_type=clean_mime, overrides={"provider": "gemini"})

        raise ValueError(
            "Voice transcription needs browser speech support or a Gemini/OpenAI API key configured in Settings."
        )

    def ask_slides(
        self,
        question: str,
        scope: str = "all",
        semester: str = "",
        subject: str = "",
        unit: str = "",
        file_path: str = "",
        current_page: Optional[int] = None,
        history: Optional[List[Dict[str, str]]] = None,
        overrides: Optional[Dict[str, Any]] = None,
    ) -> Dict[str, Any]:
        q = (question or "").strip()
        if not q:
            raise ValueError("Please enter a question.")

        cfg = self._load_raw_config()
        ov = overrides or {}
        provider = (ov.get("provider") or cfg["provider"]).strip().lower()
        model = (ov.get("model") or cfg["models"].get(provider) or PROVIDERS_META.get(provider, {}).get("default_model", "")).strip()
        raw_key = ov.get("api_key")
        if raw_key and "••••" not in str(raw_key):
            api_key = str(raw_key).strip()
        else:
            api_key = (cfg["keys"].get(provider) or "").strip()
        base_url = (ov.get("base_url") or cfg["base_urls"].get(provider) or PROVIDERS_META.get(provider, {}).get("default_base_url", "")).strip()

        all_docs = self.discover_slides(include_combined_duplicates=False)
        scoped_docs = self._filter_docs(
            all_docs,
            scope=scope,
            semester=semester,
            subject=subject,
            unit=unit,
            file_path=file_path,
        )

        # Render currently viewed slide image if user asks from inside the slide viewer
        image_b64: Optional[str] = None
        if file_path and current_page:
            page_png = self.render_slide_page_png(file_path, int(current_page), max_dim=1200)
            if page_png:
                image_b64 = base64.b64encode(page_png).decode("ascii")

        if not scoped_docs:
            # Allow natural-language planner actions (e.g., adding an assignment) even before slides sync when scope == "all"
            is_task_prompt = any(w in q.lower() for w in ("assignment", "homework", "due", "deadline", "remind", "task"))
            if scope == "all" and is_task_prompt:
                context_text = "(No PDF slides found yet; answering in academic assistant & assignment planner mode.)"
                sources = []
            else:
                raise ValueError("No PDF slides found for the selected scope. Sync or check your slides folder.")
        else:
            context_text, sources = self._select_relevant_context(
                q,
                scoped_docs,
                current_file_path=file_path,
                current_page=current_page,
            )
            if not context_text:
                if image_b64 and file_path and current_page:
                    context_text = (
                        f"[CURRENTLY VIEWED SLIDE PAGE: {Path(file_path).name} | path={file_path} | Page {current_page}]\n"
                        "(This slide appears to be scanned/image-only; inspect the attached slide image directly.)"
                    )
                    sources = [{
                        "file_path": file_path,
                        "title": Path(file_path).stem,
                        "breadcrumb": file_path,
                        "page": int(current_page),
                        "is_current_page": True,
                        "snippet": "Attached slide image",
                    }]
                else:
                    raise ValueError("The selected slides did not contain extractable text (they may be scanned images).")

        subjects = sorted({
            *{d["subject"] for d in all_docs if d.get("subject")},
            *{a.get("subject_name", "") for a in self.db.get_all_attendance() if a.get("subject_name")},
        })
        today_str = datetime.now().strftime("%Y-%m-%d (%A)")

        viewer_note = ""
        if current_page and file_path:
            viewer_note = (
                f"\nACTIVE VIEWER CONTEXT: The student is currently looking at `{file_path}` Page {current_page} "
                f"in the PDF viewer (its text and rendered slide image are attached). When they ask deictic questions "
                f"like 'what is this thing I am looking at?' or 'explain this diagram/formula', focus directly on "
                f"[CURRENTLY VIEWED SLIDE PAGE] and the attached screenshot.\n"
            )

        system_prompt = (
            "You are Better PESU Study AI, a clear, concise academic assistant for a PES University student.\n"
            f"Today's date: {today_str}\n"
            f"Known subjects: {', '.join(subjects[:25]) if subjects else 'General'}\n"
            f"{viewer_note}"
            "Answer the student's question accurately using the lecture slide excerpts (and any attached slide screenshot or student sticky notes) provided below.\n"
            "Rules:\n"
            "1. Ground your explanation in the provided slide content.\n"
            "2. Cite exact slide sources inline using single-page citations like `[Filename | Page X]` or `[Page X]` (these become clickable jump links in the UI!).\n"
            "3. Format clearly with clean headings, concise bullet points, code blocks, or equations.\n"
            "4. VISUALS & DIAGRAMS (STRICT RULES):\n"
            "   - NEVER generate AI images and NEVER search or link external/Google images.\n"
            "   - ONLY emit `[[SLIDE_IMAGE: <exact path from SOURCE> | page=<N> | caption=<short caption>]]` when displaying a real lecture slide screenshot directly helps explain the answer.\n"
            "   - Whenever a structural diagram, flowchart, memory layout, tree, pipeline, or state machine helps explain a concept, draw a crisp **ASCII / Unicode box-and-arrow diagram** inside a fenced ``` code block using characters like `┌─┐`, `│`, `└─┘`, `──►`, `[ ]`.\n"
            "5. ACTIONS — ADDING ASSIGNMENTS:\n"
            "   - Whenever the user asks you to add, create, schedule, or remind them about an assignment/homework/submission, emit:\n"
            "     [[ADD_ASSIGNMENT: title=<concise title> | subject=<subject name> | due_date=<YYYY-MM-DD> | priority=<low|medium|high> | notes=<optional short notes>]]\n"
            "   - Compute exact YYYY-MM-DD dates relative to today's date above (e.g., 'Friday', 'tomorrow', 'next Monday'). Confirm cleanly in your text reply.\n\n"
            f"=== LECTURE SLIDES CONTEXT ({len(scoped_docs)} PDFs in scope) ===\n\n"
            f"{context_text}"
        )

        messages: List[Dict[str, str]] = []
        for turn in (history or [])[-8:]:
            role = turn.get("role", "user")
            content = (turn.get("content") or "").strip()
            if content and role in ("user", "assistant"):
                messages.append({"role": role, "content": content})
        messages.append({"role": "user", "content": q})

        raw_answer = self._call_provider(
            provider=provider,
            model=model,
            api_key=api_key,
            base_url=base_url,
            system_prompt=system_prompt,
            messages=messages,
            temperature=cfg["temperature"],
            max_tokens=3072,
            image_b64=image_b64,
            image_mime="image/png",
        )

        answer, visuals = self._resolve_answer_visuals(raw_answer, scoped_docs, overrides=overrides)
        answer, actions = self._resolve_answer_actions(answer)

        return {
            "answer": answer,
            "provider": provider,
            "model": model,
            "scope": scope,
            "current_page": current_page,
            "slides_searched": len(scoped_docs),
            "sources": sources,
            "visuals": visuals,
            "actions": actions,
        }

    def generate_study_set(
        self,
        mode: str = "flashcards",
        question_type: str = "mixed",
        scope: str = "all",
        semester: str = "",
        subject: str = "",
        unit: str = "",
        file_path: str = "",
        current_page: Optional[int] = None,
        count: int = 8,
        focus_topics: Optional[List[str]] = None,
        overrides: Optional[Dict[str, Any]] = None,
    ) -> Dict[str, Any]:
        """Generate interactive flashcards or PESU-style ISA/ESA quiz questions from scoped slides."""
        cfg = self._load_raw_config()
        ov = overrides or {}
        provider = (ov.get("provider") or cfg["provider"]).strip().lower()
        model = (ov.get("model") or cfg["models"].get(provider) or PROVIDERS_META.get(provider, {}).get("default_model", "")).strip()
        raw_key = ov.get("api_key")
        if raw_key and "••••" not in str(raw_key):
            api_key = str(raw_key).strip()
        else:
            api_key = (cfg["keys"].get(provider) or "").strip()
        base_url = (ov.get("base_url") or cfg["base_urls"].get(provider) or PROVIDERS_META.get(provider, {}).get("default_base_url", "")).strip()

        all_docs = self.discover_slides(include_combined_duplicates=False)
        scoped_docs = self._filter_docs(
            all_docs,
            scope=scope,
            semester=semester,
            subject=subject,
            unit=unit,
            file_path=file_path,
        )
        if not scoped_docs:
            raise ValueError("No PDF slides found for this scope. Sync or open a lecture slide first.")

        safe_count = max(3, min(15, int(count or 8)))
        focus_str = ", ".join(t.strip() for t in (focus_topics or []) if str(t).strip())
        query_seed = focus_str or "key concepts definitions formulas theorems mechanisms examples"
        context_text, sources = self._select_relevant_context(
            query_seed,
            scoped_docs,
            max_chars=36000,
            current_file_path=file_path,
            current_page=current_page,
        )
        if not context_text:
            raise ValueError("Selected slides did not contain extractable text.")

        clean_mode = "quiz" if str(mode).lower().strip() == "quiz" else "flashcards"
        q_type = str(question_type or "mixed").lower().strip()
        focus_rule = f"\nFocus specifically on these missed/weak topics: {focus_str}.\n" if focus_str else ""

        if clean_mode == "flashcards":
            schema_desc = (
                'Return STRICT JSON only: {"items": [{"id": 1, "type": "flashcard", "topic": "<short topic tag>", '
                '"front": "<concise question or concept prompt>", "answer": "<clear memorable answer/definition>", '
                '"explanation": "<why it matters or example>", "page": 1, "file_path": "<optional path>"}]}'
            )
            prompt_task = f"Create {safe_count} high-yield study flashcards grounded in the slides below."
        else:
            schema_desc = (
                'Return STRICT JSON only: {"items": [{"id": 1, "type": "mcq" | "2-mark" | "4-mark", '
                '"topic": "<short topic tag>", "marks": 1 | 2 | 4, "question": "<PESU ISA-style question>", '
                '"options": ["A", "B", "C", "D"] (required array of 4 strings ONLY when type=="mcq", else []), '
                '"correct_index": 0 (0-3 when type=="mcq", else null), '
                '"answer": "<model answer / marking scheme>", "explanation": "<step-by-step explanation>", "page": 1, "file_path": "<optional path>"}]}'
            )
            prompt_task = f"Create {safe_count} PESU ISA/ESA practice questions (requested mix: {q_type}) grounded in the slides below."

        system_prompt = (
            "You are Better PESU Quiz & Flashcard Generator.\n"
            f"{prompt_task}{focus_rule}\n"
            f"{schema_desc}\n"
            "Output ONLY valid JSON with no markdown commentary outside the JSON.\n\n"
            f"=== SLIDES CONTEXT ===\n{context_text}"
        )

        raw = self._call_provider(
            provider=provider,
            model=model,
            api_key=api_key,
            base_url=base_url,
            system_prompt=system_prompt,
            messages=[{"role": "user", "content": f"Generate {safe_count} {clean_mode} items now as valid JSON."}],
            temperature=0.35,
            max_tokens=3072,
        )

        # Robustly parse JSON (strip ```json fences if present)
        stripped = raw.strip()
        fence = re.search(r"```(?:json)?\s*([\s\S]*?)```", stripped, re.IGNORECASE)
        if fence:
            stripped = fence.group(1).strip()
        else:
            brace_start = stripped.find("{")
            brace_end = stripped.rfind("}")
            if brace_start >= 0 and brace_end > brace_start:
                stripped = stripped[brace_start:brace_end + 1]

        parsed = json.loads(stripped)
        raw_items = parsed.get("items") if isinstance(parsed, dict) else (parsed if isinstance(parsed, list) else [])
        items: List[Dict[str, Any]] = []
        default_fp = scoped_docs[0]["file_path"] if scoped_docs else file_path

        for idx, it in enumerate(raw_items or [], start=1):
            if not isinstance(it, dict):
                continue
            itype = str(it.get("type") or ("flashcard" if clean_mode == "flashcards" else "mcq")).lower()
            options = [str(o) for o in (it.get("options") or [])] if isinstance(it.get("options"), list) else []
            c_idx = it.get("correct_index")
            try:
                c_idx = int(c_idx) if c_idx is not None else (0 if itype == "mcq" else None)
            except (TypeError, ValueError):
                c_idx = 0 if itype == "mcq" else None
            front = str(it.get("front") or it.get("question") or "").strip()
            ans = str(it.get("answer") or (options[c_idx] if itype == "mcq" and c_idx is not None and 0 <= c_idx < len(options) else "")).strip()
            if not front:
                continue
            items.append({
                "id": idx,
                "type": itype,
                "topic": str(it.get("topic") or subject or "General").strip(),
                "marks": int(it.get("marks") or (1 if itype in ("mcq", "flashcard") else (2 if "2" in itype else 4))),
                "front": front,
                "question": front,
                "options": options,
                "correct_index": c_idx,
                "answer": ans,
                "explanation": str(it.get("explanation") or "").strip(),
                "page": max(1, int(it.get("page") or current_page or 1)),
                "file_path": str(it.get("file_path") or default_fp),
            })

        if not items:
            raise ValueError("AI could not generate valid study items from this scope. Try again or broaden scope.")

        return {
            "mode": clean_mode,
            "items": items,
            "model": model,
            "slides_searched": len(scoped_docs),
            "sources": sources[:8],
        }

/* =====================================================================
   Better PESU Acad — Primary Application Script
   Full implementation of the Study Space with PDF Viewer & Pomodoro Timer,
   Course Materials Tree, Fullscreen Focus Mode, and Academic Companion Hubs.
   ===================================================================== */

const $ = id => document.getElementById(id);
const openModal = id => {
  if (id === 'modal-login') resetLoginModalState();
  $(id)?.classList.remove('hidden');
};
const closeModal = id => { $(id)?.classList.add('hidden'); };
const nav = $('navigation');

function showToast(message, type = 'info', duration = 3400) {
  const container = $('toast-container');
  if (!container) return;
  const item = document.createElement('div');
  item.className = `toast-item toast-${type}`;

  const dot = document.createElement('span');
  dot.className = 'toast-dot';
  const text = document.createElement('span');
  text.textContent = String(message || '');

  item.append(dot, text);
  container.append(item);

  const dismiss = () => {
    item.style.opacity = '0';
    item.style.transform = 'translateY(6px)';
    item.style.transition = 'opacity 0.16s ease, transform 0.16s ease';
    setTimeout(() => item.remove(), 170);
  };
  item.addEventListener('click', dismiss);
  setTimeout(dismiss, duration);
}

function inAppConfirm(message, title = 'Confirm Action', confirmLabel = 'Confirm') {
  return new Promise(resolve => {
    const modal = $('modal-confirm');
    if (!modal) {
      resolve(true);
      return;
    }
    const titleEl = $('confirm-title');
    const msgEl = $('confirm-message');
    const okBtn = $('confirm-ok-btn');
    const cancelBtn = $('confirm-cancel-btn');
    const closeBtn = $('confirm-close-btn');

    if (titleEl) titleEl.textContent = title;
    if (msgEl) msgEl.textContent = message;
    if (okBtn) okBtn.textContent = confirmLabel;

    const cleanup = result => {
      modal.classList.add('hidden');
      okBtn?.removeEventListener('click', onOk);
      cancelBtn?.removeEventListener('click', onCancel);
      closeBtn?.removeEventListener('click', onCancel);
      modal.removeEventListener('click', onBackdrop);
      document.removeEventListener('keydown', onKey);
      resolve(result);
    };
    const onOk = () => cleanup(true);
    const onCancel = () => cleanup(false);
    const onBackdrop = e => { if (e.target === modal) cleanup(false); };
    const onKey = e => { if (e.key === 'Escape') cleanup(false); };

    okBtn?.addEventListener('click', onOk);
    cancelBtn?.addEventListener('click', onCancel);
    closeBtn?.addEventListener('click', onCancel);
    modal.addEventListener('click', onBackdrop);
    document.addEventListener('keydown', onKey);
    modal.classList.remove('hidden');
  });
}

let selectedFile = null;
let courses = {};
let totalFiles = 0;
let currentDoc = null;
let catalog = new Map();
let activeLibraryTab = 'library';
let activeModule = 'study';

// Helper to create buttons
const createButton = (className, label, handler) => {
  const button = document.createElement('button');
  button.className = className;
  button.textContent = label;
  button.addEventListener('click', handler);
  return button;
};

function escapeHtml(str) {
  return String(str ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

const fileURL = path => '/files/' + path.replace(/^slides[\\/]/i, '').split(/[\\/]/).map(encodeURIComponent).join('/');

// =========================================================
// 1. PRIMARY STUDY WORKSPACE & PDF VIEWER
// =========================================================

let currentPdfPage = 1;
let totalPdfPages = 1;
let activePdfDoc = null;
let pdfZoomScale = 1.0;
let basePageWidth = 720;
let basePageHeight = 405;
let renderedPages = new Set();
let renderingPages = new Set();
let activeRenderTasks = new Map();
let renderDebounceTimer = null;
let scrollRafPending = false;
let searchDebounceTimer = null;
let pdfLoadGeneration = 0;

function updatePdfPageUI() {
  const pageInput = $('pdf-page-input');
  if (pageInput && document.activeElement !== pageInput) {
    pageInput.value = currentPdfPage;
    pageInput.max = totalPdfPages > 1 ? totalPdfPages : 1;
  }
  const pageTotal = $('pdf-page-total');
  if (pageTotal) {
    pageTotal.textContent = `/ ${totalPdfPages}`;
  }
  const indicator = $('pdf-page-indicator');
  if (indicator && !pageInput) {
    if (totalPdfPages > 1) {
      indicator.textContent = `Page ${currentPdfPage} / ${totalPdfPages}`;
    } else {
      indicator.textContent = `Page ${currentPdfPage}`;
    }
  }
  const prevBtn = $('btn-pdf-prev');
  if (prevBtn) prevBtn.disabled = currentPdfPage <= 1;
  const nextBtn = $('btn-pdf-next');
  if (nextBtn) nextBtn.disabled = (totalPdfPages > 1 && currentPdfPage >= totalPdfPages);
  const copilotBadge = $('study-ai-page-badge');
  if (copilotBadge) {
    copilotBadge.textContent = totalPdfPages > 1 ? `Page ${currentPdfPage} / ${totalPdfPages}` : `Page ${currentPdfPage}`;
  }
  if (typeof syncCurrentPageNoteUI === 'function') syncCurrentPageNoteUI();
}

function setSidebarCollapsed(collapsed) {
  const shell = $('app-shell');
  const restoreBtn = $('btn-expand-sidebar');
  if (!shell) return;
  shell.classList.toggle('sidebar-collapsed', Boolean(collapsed));
  restoreBtn?.classList.toggle('hidden', !collapsed);
  try { localStorage.setItem('betterpesu-sidebar-collapsed', collapsed ? '1' : '0'); } catch (_) {}
  setTimeout(() => {
    if (activePdfDoc && typeof fitPdfToScreen === 'function' && pdfFitMode) {
      // keep current zoom scale smoothly; no jump
    }
  }, 200);
}

$('btn-collapse-sidebar')?.addEventListener('click', () => setSidebarCollapsed(true));
$('btn-expand-sidebar')?.addEventListener('click', () => setSidebarCollapsed(false));

function updatePdfZoomUI() {
  const zoomInd = $('pdf-zoom-indicator');
  if (zoomInd) {
    zoomInd.textContent = `${Math.round(pdfZoomScale * 100)}%`;
  }
}

function setPdfZoom(newScale) {
  newScale = Math.max(0.4, Math.min(3.5, Math.round(newScale * 100) / 100));
  if (Math.abs(newScale - pdfZoomScale) < 0.01) return;

  const viewportEl = $('pdf-scroll-viewport');
  const prevScrollTop = viewportEl ? viewportEl.scrollTop : 0;
  const prevScrollHeight = viewportEl ? viewportEl.scrollHeight : 1;
  const scrollRatio = prevScrollTop / Math.max(1, prevScrollHeight);

  pdfZoomScale = newScale;
  updatePdfZoomUI();

  // Resize all wrappers immediately for snappy visual response
  const scaledWidth = Math.floor(basePageWidth * pdfZoomScale);
  const scaledHeight = Math.floor(basePageHeight * pdfZoomScale);
  const wrappers = document.querySelectorAll('.pdf-page-wrapper');
  wrappers.forEach(wrap => {
    wrap.style.width = `${scaledWidth}px`;
    wrap.style.height = `${scaledHeight}px`;
    const canvas = wrap.querySelector('canvas');
    if (canvas) {
      canvas.style.width = `${scaledWidth}px`;
      canvas.style.height = `${scaledHeight}px`;
    }
  });

  // Re-render visible pages at the new scale
  cancelAllPdfRenderTasks();
  renderedPages.clear();
  scheduleVisiblePagesRender();

  // Preserve relative scroll position
  if (viewportEl) {
    requestAnimationFrame(() => {
      viewportEl.scrollTop = scrollRatio * viewportEl.scrollHeight;
    });
  }
}

let pdfDisplayFilter = 'day';
let pdfFitMode = 'width';
let pdfPageLayout = 'continuous';

try {
  pdfDisplayFilter = localStorage.getItem('betterpesu-pdf-filter') || 'day';
  pdfFitMode = localStorage.getItem('betterpesu-pdf-fit') || 'width';
  pdfPageLayout = localStorage.getItem('betterpesu-pdf-layout') || 'continuous';
} catch (_) {}

function applyPdfFilter(nextFilter) {
  const valid = ['day', 'night', 'eye', 'vintage', 'invert'].includes(nextFilter) ? nextFilter : 'day';
  pdfDisplayFilter = valid;
  try { localStorage.setItem('betterpesu-pdf-filter', valid); } catch (_) {}
  const stage = $('pdf-stage');
  if (stage) stage.setAttribute('data-filter', valid);
  document.querySelectorAll('#pdf-display-menu [data-filter]').forEach(btn => {
    btn.classList.toggle('active', btn.dataset.filter === valid);
  });
}

function applyPdfLayout(nextLayout) {
  const valid = ['single', 'continuous'].includes(nextLayout) ? nextLayout : 'continuous';
  pdfPageLayout = valid;
  try { localStorage.setItem('betterpesu-pdf-layout', valid); } catch (_) {}
  const container = $('pdf-pages-container');
  const viewportEl = $('pdf-scroll-viewport');
  if (container) container.setAttribute('data-layout', valid);
  if (viewportEl) {
    viewportEl.style.scrollSnapType = (valid === 'continuous') ? 'y mandatory' : 'none';
  }
  document.querySelectorAll('#pdf-display-menu [data-layout]').forEach(btn => {
    btn.classList.toggle('active', btn.dataset.layout === valid);
  });
  updateVisiblePageSetForLayout();
  scheduleVisiblePagesRender();
}

function updateVisiblePageSetForLayout() {
  const wrappers = document.querySelectorAll('.pdf-page-wrapper');
  if (!wrappers.length) return;
  const isSingle = pdfPageLayout === 'single';

  wrappers.forEach(w => {
    const p = parseInt(w.dataset.page, 10);
    const show = isSingle ? (p === currentPdfPage) : true;
    w.style.display = show ? 'flex' : 'none';
    w.classList.toggle('active-page', p === currentPdfPage);
  });
}

function fitPdfToScreen(forcedMode = null) {
  const viewportEl = $('pdf-scroll-viewport');
  if (!viewportEl || !basePageWidth || !basePageHeight) return;
  if (forcedMode) {
    pdfFitMode = forcedMode === 'height' ? 'height' : 'width';
    try { localStorage.setItem('betterpesu-pdf-fit', pdfFitMode); } catch (_) {}
    document.querySelectorAll('#pdf-display-menu [data-fit]').forEach(btn => {
      btn.classList.toggle('active', btn.dataset.fit === pdfFitMode);
    });
  }
  const availWidth = viewportEl.clientWidth - 40;
  const availHeight = viewportEl.clientHeight - 40;
  if (availWidth <= 0 || availHeight <= 0) return;
  const scaleW = availWidth / basePageWidth;
  const scaleH = availHeight / basePageHeight;
  const optimal = pdfFitMode === 'height' ? scaleH : (forcedMode === 'width' ? scaleW : Math.min(scaleW, scaleH));
  setPdfZoom(Math.max(0.4, Math.min(3.5, optimal)));
}

function buildPagePlaceholders() {
  const container = $('pdf-pages-container');
  if (!container) return;
  container.replaceChildren();
  renderedPages.clear();
  renderingPages.clear();

  const scaledWidth = Math.floor(basePageWidth * pdfZoomScale);
  const scaledHeight = Math.floor(basePageHeight * pdfZoomScale);

  const fragment = document.createDocumentFragment();
  for (let i = 1; i <= totalPdfPages; i++) {
    const wrap = document.createElement('div');
    wrap.className = 'pdf-page-wrapper pdf-page-placeholder' + (i === currentPdfPage ? ' active-page' : '');
    wrap.id = `pdf-page-wrap-${i}`;
    wrap.dataset.page = String(i);
    wrap.style.width = `${scaledWidth}px`;
    wrap.style.height = `${scaledHeight}px`;

    const span = document.createElement('span');
    span.textContent = `Slide ${i} / ${totalPdfPages}`;
    wrap.appendChild(span);

    fragment.appendChild(wrap);
  }
  container.appendChild(fragment);
}

function cancelAllPdfRenderTasks() {
  for (const task of activeRenderTasks.values()) {
    try { task?.cancel?.(); } catch (_) {}
  }
  activeRenderTasks.clear();
  renderingPages.clear();
}

function scheduleVisiblePagesRender() {
  if (renderDebounceTimer) clearTimeout(renderDebounceTimer);
  renderDebounceTimer = setTimeout(renderVisiblePages, 45);
}

async function renderVisiblePages() {
  if (!activePdfDoc) return;
  const viewportEl = $('pdf-scroll-viewport');
  if (!viewportEl) return;

  const vpTop = viewportEl.scrollTop;
  const vpBottom = vpTop + viewportEl.clientHeight;
  const buffer = Math.max(300, viewportEl.clientHeight * 1.1);

  const wrappers = viewportEl.querySelectorAll('.pdf-page-wrapper');
  const toRender = [];

  for (const wrap of wrappers) {
    const pageNum = parseInt(wrap.dataset.page, 10);
    if (wrap.style.display === 'none') continue;
    const top = wrap.offsetTop;
    const bottom = top + wrap.offsetHeight;
    const isVisibleOrNear = (bottom >= vpTop - buffer) && (top <= vpBottom + buffer);

    if (isVisibleOrNear) {
      if (!renderedPages.has(pageNum) && !renderingPages.has(pageNum)) {
        toRender.push(pageNum);
      }
    } else if (renderedPages.has(pageNum) && Math.abs(pageNum - currentPdfPage) > 4) {
      // Aggressive memory & GPU canvas cleanup for large multi-hundred-page PDFs on Windows
      const canvas = wrap.querySelector('canvas');
      if (canvas) {
        canvas.width = 0;
        canvas.height = 0;
        canvas.remove();
        renderedPages.delete(pageNum);
        wrap.classList.add('pdf-page-placeholder');
        if (!wrap.querySelector('span')) {
          const span = document.createElement('span');
          span.textContent = `Slide ${pageNum} / ${totalPdfPages}`;
          wrap.appendChild(span);
        }
      }
    }
  }

  // Prioritize closest pages to currentPdfPage & cap concurrent canvas renders to 2
  toRender.sort((a, b) => Math.abs(a - currentPdfPage) - Math.abs(b - currentPdfPage));
  const maxConcurrent = 2;
  const availableSlots = Math.max(0, maxConcurrent - renderingPages.size);
  if (availableSlots <= 0 || toRender.length === 0) return;

  const batch = toRender.slice(0, availableSlots);
  await Promise.all(batch.map(p => renderSinglePage(p)));
  if (toRender.length > availableSlots && activePdfDoc) {
    requestAnimationFrame(() => scheduleVisiblePagesRender());
  }
}

async function renderSinglePage(pageNum) {
  if (renderingPages.has(pageNum) || renderedPages.has(pageNum) || !activePdfDoc) return;
  const gen = pdfLoadGeneration;
  const doc = activePdfDoc;
  renderingPages.add(pageNum);
  try {
    const wrap = $(`pdf-page-wrap-${pageNum}`);
    if (!wrap || gen !== pdfLoadGeneration) return;

    const page = await doc.getPage(pageNum);
    if (gen !== pdfLoadGeneration) return;
    const viewport = page.getViewport({ scale: pdfZoomScale });
    const dpr = Math.min(window.devicePixelRatio || 1, 2);

    let canvas = wrap.querySelector('canvas');
    if (!canvas) {
      canvas = document.createElement('canvas');
      canvas.className = 'pdf-page-canvas';
      const placeholderSpan = wrap.querySelector('span');
      if (placeholderSpan) placeholderSpan.remove();
      wrap.appendChild(canvas);
    }

    canvas.width = Math.floor(viewport.width * dpr);
    canvas.height = Math.floor(viewport.height * dpr);
    canvas.style.width = `${Math.floor(viewport.width)}px`;
    canvas.style.height = `${Math.floor(viewport.height)}px`;
    wrap.style.width = `${Math.floor(viewport.width)}px`;
    wrap.style.height = `${Math.floor(viewport.height)}px`;

    const ctx = canvas.getContext('2d', { alpha: false });
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

    const renderTask = page.render({
      canvasContext: ctx,
      viewport: viewport
    });
    activeRenderTasks.set(pageNum, renderTask);

    await renderTask.promise;
    if (gen !== pdfLoadGeneration) return;
    renderedPages.add(pageNum);
    wrap.classList.remove('pdf-page-placeholder');
  } catch (err) {
    if (err?.name !== 'RenderingCancelledException') {
      console.warn(`Render error page ${pageNum}:`, err);
    }
  } finally {
    activeRenderTasks.delete(pageNum);
    renderingPages.delete(pageNum);
  }
}

let isProgrammaticScrolling = false;
let programmaticScrollTimer = null;

// Scroll Tracking (rAF-throttled & offsetTop-based to avoid Windows layout reflow stalls)
function onPdfViewportScroll() {
  if (isProgrammaticScrolling) return;
  if (!activePdfDoc || totalPdfPages <= 1) return;
  if (scrollRafPending) return;
  scrollRafPending = true;
  requestAnimationFrame(() => {
    scrollRafPending = false;
    if (isProgrammaticScrolling || !activePdfDoc) return;
    const viewportEl = $('pdf-scroll-viewport');
    if (!viewportEl) return;

    const centerY = viewportEl.scrollTop + (viewportEl.clientHeight / 2);
    const wrappers = viewportEl.querySelectorAll('.pdf-page-wrapper');
    let closestPage = currentPdfPage;
    let minDiff = Infinity;

    for (const wrap of wrappers) {
      if (wrap.style.display === 'none') continue;
      const wrapCenterY = wrap.offsetTop + (wrap.offsetHeight / 2);
      const diff = Math.abs(wrapCenterY - centerY);
      if (diff < minDiff) {
        minDiff = diff;
        closestPage = parseInt(wrap.dataset.page, 10);
      } else if (wrap.offsetTop > centerY + viewportEl.clientHeight) {
        break;
      }
    }

    if (closestPage !== currentPdfPage && closestPage >= 1 && closestPage <= totalPdfPages) {
      const prevEl = $(`pdf-page-wrap-${currentPdfPage}`);
      const nextEl = $(`pdf-page-wrap-${closestPage}`);
      prevEl?.classList.remove('active-page');
      nextEl?.classList.add('active-page');
      currentPdfPage = closestPage;
      updatePdfPageUI();
      saveCurrentViewState();
    }

    scheduleVisiblePagesRender();
  });
}

function goToPdfPage(pageNum) {
  scrollToPdfPage(pageNum, false);
}

function scrollToPdfPage(pageNum, smooth = false) {
  pageNum = Math.max(1, Math.min(totalPdfPages, pageNum));
  currentPdfPage = pageNum;
  updatePdfPageUI();
  updateVisiblePageSetForLayout();

  if (activePdfDoc) {
    const viewportEl = $('pdf-scroll-viewport');
    const wrap = $(`pdf-page-wrap-${pageNum}`);
    if (viewportEl && wrap) {
      if (pdfPageLayout === 'single') {
        viewportEl.scrollTop = 0;
        renderSinglePage(pageNum);
        saveCurrentViewState();
        return;
      }

      isProgrammaticScrolling = true;
      if (programmaticScrollTimer) clearTimeout(programmaticScrollTimer);

      // Temporarily disable CSS scroll-snap so browser doesn't clamp intermediate scroll
      viewportEl.style.scrollSnapType = 'none';

      // Calculate target scrollTop centering wrap in viewport
      const targetTop = Math.max(0, wrap.offsetTop - Math.max(0, (viewportEl.clientHeight - wrap.offsetHeight) / 2));

      if (smooth) {
        viewportEl.scrollTo({ top: targetTop, behavior: 'smooth' });
      } else {
        viewportEl.scrollTop = targetTop;
      }

      const allWrappers = viewportEl.querySelectorAll('.pdf-page-wrapper');
      allWrappers.forEach(w => w.classList.toggle('active-page', parseInt(w.dataset.page, 10) === pageNum));

      // Immediately render target page without waiting for debounce
      renderSinglePage(pageNum);
      scheduleVisiblePagesRender();

      programmaticScrollTimer = setTimeout(() => {
        viewportEl.style.scrollSnapType = (pdfPageLayout === 'continuous') ? 'y mandatory' : 'none';
        isProgrammaticScrolling = false;
        // Sync final page position
        onPdfViewportScroll();
      }, smooth ? 250 : 80);
    }
  } else {
    // Fallback for iframe mode
    goToPdfPageIframe(pageNum);
  }

  saveCurrentViewState();
}

function nextPdfPage() {
  if (currentPdfPage < totalPdfPages) {
    scrollToPdfPage(Math.min(totalPdfPages, currentPdfPage + 1), false);
  }
}

function prevPdfPage() {
  if (currentPdfPage > 1) {
    scrollToPdfPage(Math.max(1, currentPdfPage - 1), false);
  }
}

function goToPdfPageIframe(pageNum) {
  const viewer = $('pdf-viewer');
  if (!viewer || !currentDoc) return;
  const targetUrl = `${fileURL(currentDoc)}#page=${pageNum}&toolbar=1&navpanes=0`;
  try {
    if (viewer.contentWindow?.location) {
      viewer.contentWindow.location.replace(targetUrl);
    } else {
      viewer.src = targetUrl;
    }
  } catch (_) {
    viewer.src = targetUrl;
  }
}

function resetViewerToEmptyState(message = 'Select a PDF from the library to preview it.') {
  currentDoc = null;
  selectedFile?.classList.remove('selected');
  selectedFile = null;
  $('pdf-page-controls')?.classList.add('hidden');
  $('pdf-zoom-controls')?.classList.add('hidden');
  $('pdf-display-wrap')?.classList.add('hidden');
  $('study-fullscreen')?.classList.add('hidden');
  $('btn-pin-page')?.classList.add('hidden');
  $('btn-page-note')?.classList.add('hidden');
  $('btn-ask-ai-doc')?.classList.add('hidden');
  $('bookmark-current')?.classList.add('hidden');
  $('btn-open-native')?.classList.add('hidden');
  $('btn-reveal-finder')?.classList.add('hidden');
  $('btn-save-copy')?.classList.add('hidden');
  $('pdf-stage')?.classList.add('hidden');
  $('pdf-viewer')?.classList.add('hidden');
  const ph = $('viewer-placeholder');
  if (ph) {
    ph.classList.remove('hidden');
    const p = ph.querySelector('p');
    if (p) p.textContent = message;
  }
  $('document-title').textContent = 'Choose a lecture to get started';
  $('document-path').textContent = 'Browse your courses on the left.';
}

async function openFile(file, title, breadcrumb, button, initialPage = 1, options = {}) {
  if (!file.path || !String(file.name || file.path).toLowerCase().endsWith('.pdf')) return;
  const silentMissing = Boolean(options?.silentMissing);
  const url = fileURL(file.path);

  try {
    const headRes = await fetch(url, { method: 'HEAD', cache: 'no-store' });
    if (!headRes.ok) {
      resetViewerToEmptyState('This slide PDF is not downloaded on this device yet. Click "Sync Selected Semester" or "Wi-Fi Sync" to download it.');
      if (!silentMissing) {
        showToast('Slide PDF not found on this device — sync materials to download it.', 'warning');
      }
      return;
    }
  } catch (_) {
    if (!silentMissing) {
      showToast('Could not verify slide PDF.', 'warning');
    }
    return;
  }

  if (activeModule !== 'study') {
    switchModule('study');
  }
  selectedFile?.classList.remove('selected');
  selectedFile = button;
  button?.classList.add('selected');

  currentDoc = file.path;
  currentPdfPage = initialPage || 1;
  totalPdfPages = 1;
  updatePdfPageUI();

  $('pdf-page-controls')?.classList.remove('hidden');
  $('pdf-zoom-controls')?.classList.remove('hidden');
  $('pdf-display-wrap')?.classList.remove('hidden');
  $('study-fullscreen')?.classList.remove('hidden');
  $('btn-pin-page')?.classList.remove('hidden');
  $('btn-page-note')?.classList.remove('hidden');
  $('btn-ask-ai-doc')?.classList.remove('hidden');
  $('bookmark-current')?.classList.remove('hidden');
  $('btn-open-native')?.classList.remove('hidden');
  $('btn-reveal-finder')?.classList.remove('hidden');
  $('btn-save-copy')?.classList.remove('hidden');
  $('viewer-placeholder')?.classList.add('hidden');

  $('document-title').textContent = title;
  $('document-path').textContent = breadcrumb;
  $('file-count').textContent = 'Loading lecture slides…';

  updateBookmarkButton();
  syncCurrentPageNoteUI();
  recordRecentFile(file.path, title, breadcrumb);
  saveCurrentViewState();

  // Cancel previous PDF render tasks & release worker memory cleanly before loading next slide
  pdfLoadGeneration += 1;
  cancelAllPdfRenderTasks();
  if (activePdfDoc) {
    try { await activePdfDoc.destroy(); } catch (_) {}
    activePdfDoc = null;
  }

  // Try Native High-DPI Canvas PDF.js Viewer
  if (window.pdfjsLib) {
    try {
      $('pdf-viewer')?.classList.add('hidden');
      const stage = $('pdf-stage');
      if (stage) stage.classList.remove('hidden');

      pdfjsLib.GlobalWorkerOptions.workerSrc = '/static/vendor/pdfjs/pdf.worker.min.js';
      const loadingTask = pdfjsLib.getDocument(url);
      activePdfDoc = await loadingTask.promise;
      totalPdfPages = activePdfDoc.numPages;

      const firstPage = await activePdfDoc.getPage(1);
      const initialVp = firstPage.getViewport({ scale: 1.0 });
      basePageWidth = initialVp.width || 720;
      basePageHeight = initialVp.height || 405;

      const viewportEl = $('pdf-scroll-viewport');
      const availWidth = (viewportEl?.clientWidth || 800) - 40;
      const availHeight = (viewportEl?.clientHeight || 600) - 40;
      const scaleW = availWidth / basePageWidth;
      const scaleH = availHeight / basePageHeight;
      pdfZoomScale = Math.max(0.4, Math.min(2.5, Math.min(scaleW, scaleH)));

      buildPagePlaceholders();
      applyPdfFilter(pdfDisplayFilter);
      applyPdfLayout(pdfPageLayout);
      updatePdfZoomUI();
      updatePdfPageUI();

      if (initialPage && initialPage > 1) {
        scrollToPdfPage(initialPage, false);
      } else {
        scheduleVisiblePagesRender();
        if (viewportEl) {
          viewportEl.scrollTop = 0;
          viewportEl.focus();
        }
      }
      button?.blur();

      $('file-count').textContent = `${totalPdfPages} pages ready to study`;
      return;
    } catch (err) {
      console.warn('PDF.js rendering fallback to iframe:', err);
    }
  }

  // Fallback to iframe if PDF.js is unavailable
  $('pdf-stage')?.classList.add('hidden');
  const viewer = $('pdf-viewer');
  if (viewer) {
    viewer.src = `${url}#page=${initialPage || 1}`;
    viewer.classList.remove('hidden');
  }
}

function renderNavigation(query = '') {
  nav.replaceChildren();
  let matched = 0;
  const filter = query.trim().toLowerCase();

  for (const [semesterName, subjects] of Object.entries(courses)) {
    const semGroup = document.createElement('div');
    semGroup.className = 'nav-group';
    const semBody = document.createElement('div');
    const semButton = createButton('nav-sem', '⌄  ' + semesterName, () => {
      semBody.hidden = !semBody.hidden;
    });
    semGroup.append(semButton, semBody);
    let semHasMatch = false;

    for (const [subjectName, subject] of Object.entries(subjects || {})) {
      const subjectGroup = document.createElement('div');
      const subjectBody = document.createElement('div');
      const subjectButton = createButton('nav-sub', '◈  ' + (subject.title || subjectName), () => {
        subjectBody.hidden = !subjectBody.hidden;
      });

      const subjectSync = createButton('nav-sub-sync', '↻ Sync', async () => {
        subjectSync.disabled = true;
        $('sync-status').textContent = `Starting ${subject.title || subjectName} sync…`;
        try {
          const response = await fetch('/api/sync/subject', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ semester: semesterName, subject_id: String(subject.id) })
          });
          const result = await response.json();
          if (response.status === 401) {
            openModal('modal-login');
            throw new Error('Please connect your PESU Academy account to sync materials.');
          }
          if (!response.ok) throw new Error(result.error || 'Could not sync subject');
          lastSyncRunning = true;
          startSyncPolling();
          await updateSyncStatus();
        } catch (error) {
          $('sync-status').textContent = error.message;
        } finally {
          subjectSync.disabled = false;
        }
      });
      subjectSync.title = `Sync ${subject.title || subjectName} only`;

      const subjectHeader = document.createElement('div');
      subjectHeader.className = 'nav-sub-header';
      subjectHeader.append(subjectButton, subjectSync);
      subjectGroup.append(subjectHeader, subjectBody);
      let subjectHasMatch = false;

      for (const [unitName, classes] of Object.entries(subject.units || {})) {
        const unitGroup = document.createElement('div');
        const unitBody = document.createElement('div');
        const unitButton = createButton('nav-unit', '•  ' + unitName, () => {
          unitBody.hidden = !unitBody.hidden;
        });
        unitGroup.append(unitButton, unitBody);
        let unitHasMatch = false;

        for (const lecture of classes || []) {
          for (const file of lecture.files || []) {
            if (String(file.type || '').toLowerCase() !== 'pdf' && !String(file.name || '').toLowerCase().endsWith('.pdf')) continue;
            const haystack = [semesterName, subjectName, subject.title, unitName, lecture.title, file.name].join(' ').toLowerCase();
            if (filter && !haystack.includes(filter)) continue;

            matched++;
            unitHasMatch = true;
            const isCombined = lecture.class_no === 0 || (file.name || '').includes('[Combined]');
            const btnClass = isCombined ? 'nav-file nav-file-combined' : 'nav-file';
            const displayTitle = isCombined ? `📚 All Lectures Combined (${unitName})` : (file.name || lecture.title || 'Lecture PDF');
            const button = createButton(btnClass, displayTitle, () => {
              openFile(file, displayTitle, `${semesterName} / ${subject.title || subjectName} / ${unitName}`, button);
            });
            unitBody.append(button);
          }
        }

        if (unitHasMatch) {
          subjectHasMatch = true;
          subjectBody.append(unitGroup);
          if (!filter) unitBody.hidden = true;
        }
      }

      if (subjectHasMatch) {
        semHasMatch = true;
        semBody.append(subjectGroup);
        if (!filter) subjectBody.hidden = true;
      }
    }

    if (semHasMatch) {
      nav.append(semGroup);
      if (!filter) semBody.hidden = true;
    }
  }

  if (!matched) {
    const msg = document.createElement('div');
    msg.className = 'empty';
    msg.textContent = filter ? 'No matching PDF files found.' : 'No PDF files found. Check your courses.json and slides folder.';
    nav.append(msg);
  }

  if (!filter) totalFiles = matched;
  $('file-count').textContent = `${totalFiles} lecture PDFs in your library`;
}

$('search')?.addEventListener('input', event => {
  if (searchDebounceTimer) clearTimeout(searchDebounceTimer);
  const q = event.target.value;
  searchDebounceTimer = setTimeout(() => renderNavigation(q), 120);
});

// Fullscreen Focus View (Bulletproof In-App & OS Fullscreen)
const studyWorkspace = document.querySelector('.workspace');
const studyFullscreenButton = $('study-fullscreen');
let isFocusMode = false;

function setStudyFocusMode(enabled) {
  isFocusMode = enabled;
  studyWorkspace.classList.toggle('study-fullscreen', isFocusMode);
  document.body.classList.toggle('focus-mode-active', isFocusMode);

  if (studyFullscreenButton) {
    studyFullscreenButton.textContent = isFocusMode ? '⤢ Exit Focus' : '⛶ Focus View';
    studyFullscreenButton.title = isFocusMode ? 'Exit focus mode (Esc)' : 'Fullscreen distraction-free study mode';
  }

  // Attempt OS/browser fullscreen if supported as progressive enhancement
  if (isFocusMode) {
    try {
      if (document.fullscreenEnabled && !document.fullscreenElement && studyWorkspace.requestFullscreen) {
        studyWorkspace.requestFullscreen().catch(() => {});
      }
    } catch (_) {}
  } else {
    try {
      if (document.fullscreenElement && document.exitFullscreen) {
        document.exitFullscreen().catch(() => {});
      }
    } catch (_) {}
  }

  // Refit PDF smoothly when entering/exiting focus
  if (activePdfDoc) {
    setTimeout(fitPdfToScreen, 80);
    setTimeout(fitPdfToScreen, 300);
  }
}

studyFullscreenButton?.addEventListener('click', () => {
  const isPdfOpen = !$('pdf-stage')?.classList.contains('hidden') || !$('pdf-viewer')?.classList.contains('hidden');
  if (isPdfOpen && currentDoc) {
    setStudyFocusMode(!isFocusMode);
  }
});

$('study-exit')?.addEventListener('click', () => {
  setStudyFocusMode(false);
});

// Escape key to exit focus mode
document.addEventListener('keydown', e => {
  if (e.key === 'Escape' && isFocusMode) {
    e.preventDefault();
    setStudyFocusMode(false);
  }
});

// PDF Keyboard Navigation (Arrow Keys / Page Keys: only navigates PDF, never scrolls outer page)
function handlePdfKeyNavigation(e) {
  // Never intercept when typing into an input, textarea, select, or contenteditable
  const activeEl = document.activeElement;
  const target = e.target;
  const isTyping = el => {
    if (!el) return false;
    const tag = (el.tagName || '').toUpperCase();
    return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || el.isContentEditable;
  };
  if (isTyping(activeEl) || isTyping(target)) {
    return;
  }

  const stage = $('pdf-stage');
  const viewer = $('pdf-viewer');
  const isPdfOpen = (!stage?.classList.contains('hidden')) || (!viewer?.classList.contains('hidden'));
  if (!isPdfOpen || !currentDoc) {
    return;
  }

  if (e.key === 'ArrowRight' || e.code === 'ArrowRight' || e.key === 'ArrowDown' || e.code === 'ArrowDown' || e.key === 'PageDown') {
    e.preventDefault();
    e.stopPropagation();
    nextPdfPage();
  } else if (e.key === 'ArrowLeft' || e.code === 'ArrowLeft' || e.key === 'ArrowUp' || e.code === 'ArrowUp' || e.key === 'PageUp') {
    e.preventDefault();
    e.stopPropagation();
    prevPdfPage();
  }
}

document.addEventListener('keydown', handlePdfKeyNavigation, true);

// Also attach inside iframe upon load so focus inside the PDF plugin also catches arrow keys
const pdfViewerEl = $('pdf-viewer');
if (pdfViewerEl) {
  pdfViewerEl.addEventListener('load', () => {
    try {
      pdfViewerEl.contentDocument?.addEventListener('keydown', handlePdfKeyNavigation, true);
      pdfViewerEl.contentWindow?.addEventListener('keydown', handlePdfKeyNavigation, true);
    } catch (_) {}
  });
}

// Wire up PDF Page navigation buttons
$('btn-pdf-prev')?.addEventListener('click', e => {
  e.preventDefault();
  e.stopPropagation();
  prevPdfPage();
  e.currentTarget?.blur();
  $('pdf-scroll-viewport')?.focus();
});

$('btn-pdf-next')?.addEventListener('click', e => {
  e.preventDefault();
  e.stopPropagation();
  nextPdfPage();
  e.currentTarget?.blur();
  $('pdf-scroll-viewport')?.focus();
});

// Wire up PDF Page Input & Indicator
const pageInputEl = $('pdf-page-input');
if (pageInputEl) {
  pageInputEl.addEventListener('keydown', e => {
    if (e.key === 'Enter') {
      e.preventDefault();
      e.stopPropagation();
      const val = parseInt(pageInputEl.value, 10);
      if (!isNaN(val) && val >= 1) {
        goToPdfPage(val);
      }
      pageInputEl.blur();
      $('pdf-scroll-viewport')?.focus();
    }
  });

  pageInputEl.addEventListener('change', () => {
    const val = parseInt(pageInputEl.value, 10);
    if (!isNaN(val) && val >= 1) {
      goToPdfPage(val);
    }
    pageInputEl.blur();
    $('pdf-scroll-viewport')?.focus();
  });

  pageInputEl.addEventListener('focus', () => {
    pageInputEl.select();
  });
}

$('pdf-page-total')?.addEventListener('click', () => {
  pageInputEl?.focus();
  pageInputEl?.select();
});

$('pdf-page-indicator')?.addEventListener('click', e => {
  if (e.target && e.target.id === 'pdf-page-input') return;
  pageInputEl?.focus();
  pageInputEl?.select();
});

// Viewport Scroll & Trackpad Pinch-to-Zoom
const pdfScrollViewport = $('pdf-scroll-viewport');
if (pdfScrollViewport) {
  // Click to focus viewport so arrow keys work immediately
  pdfScrollViewport.addEventListener('click', () => {
    pdfScrollViewport.focus();
  });

  // Real-time page indicator tracking on scroll
  pdfScrollViewport.addEventListener('scroll', onPdfViewportScroll, { passive: true });

  // Trackpad pinch-to-zoom (macOS Chrome, Safari, and WebKit send wheel with ctrlKey on trackpad pinch)
  pdfScrollViewport.addEventListener('wheel', e => {
    if (e.ctrlKey || e.metaKey) {
      e.preventDefault();
      const zoomFactor = Math.exp(-e.deltaY * 0.012);
      setPdfZoom(pdfZoomScale * zoomFactor);
    }
  }, { passive: false });

  // Safari / WebKit native trackpad gesture events
  let gestureBaseScale = 1.0;
  pdfScrollViewport.addEventListener('gesturestart', e => {
    e.preventDefault();
    gestureBaseScale = pdfZoomScale;
  });
  pdfScrollViewport.addEventListener('gesturechange', e => {
    e.preventDefault();
    if (gestureBaseScale && e.scale) {
      setPdfZoom(gestureBaseScale * e.scale);
    }
  });
  pdfScrollViewport.addEventListener('gestureend', e => {
    e.preventDefault();
  });
}

// PDF Zoom Toolbar Buttons
$('btn-pdf-zoom-in')?.addEventListener('click', e => {
  e.preventDefault();
  setPdfZoom(pdfZoomScale * 1.2);
});

$('btn-pdf-zoom-out')?.addEventListener('click', e => {
  e.preventDefault();
  setPdfZoom(pdfZoomScale / 1.2);
});

$('btn-pdf-zoom-fit')?.addEventListener('click', e => {
  e.preventDefault();
  fitPdfToScreen(pdfFitMode);
});

$('btn-pdf-display')?.addEventListener('click', e => {
  e.stopPropagation();
  $('pdf-display-menu')?.classList.toggle('hidden');
});

document.querySelectorAll('#pdf-display-menu [data-filter]').forEach(btn => {
  btn.addEventListener('click', () => {
    applyPdfFilter(btn.dataset.filter);
  });
});

document.querySelectorAll('#pdf-display-menu [data-fit]').forEach(btn => {
  btn.addEventListener('click', () => {
    fitPdfToScreen(btn.dataset.fit);
    $('pdf-display-menu')?.classList.add('hidden');
  });
});

document.querySelectorAll('#pdf-display-menu [data-layout]').forEach(btn => {
  btn.addEventListener('click', () => {
    applyPdfLayout(btn.dataset.layout);
    $('pdf-display-menu')?.classList.add('hidden');
  });
});

document.addEventListener('click', e => {
  const wrap = $('pdf-display-wrap');
  if (wrap && !wrap.contains(e.target)) {
    $('pdf-display-menu')?.classList.add('hidden');
  }
});

// Apply saved PDF display options on load
applyPdfFilter(pdfDisplayFilter);
applyPdfLayout(pdfPageLayout);

$('pdf-zoom-indicator')?.addEventListener('click', e => {
  e.preventDefault();
  setPdfZoom(1.0);
});

window.addEventListener('resize', () => {
  if (activePdfDoc) {
    scheduleVisiblePagesRender();
  }
});

document.addEventListener('fullscreenchange', () => {
  if (!document.fullscreenElement && isFocusMode) {
    setStudyFocusMode(false);
  }
});

// Document Actions: Native Preview, Reveal in Finder, and Save Copy
$('btn-open-native')?.addEventListener('click', async () => {
  if (!currentDoc) return;
  try {
    if (window.pywebview?.api?.open_file_native) {
      await window.pywebview.api.open_file_native(currentDoc);
    } else {
      await fetch('/api/files/open-native', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ path: currentDoc })
      });
    }
  } catch (err) {
    console.error('Failed to open native viewer:', err);
  }
});

$('btn-reveal-finder')?.addEventListener('click', async () => {
  if (!currentDoc) return;
  try {
    if (window.pywebview?.api?.reveal_in_finder) {
      await window.pywebview.api.reveal_in_finder(currentDoc);
    } else {
      await fetch('/api/files/reveal-in-finder', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ path: currentDoc })
      });
    }
  } catch (err) {
    console.error('Failed to reveal in Finder:', err);
  }
});

$('btn-save-copy')?.addEventListener('click', async () => {
  if (!currentDoc) return;
  const fileName = currentDoc.split(/[\\/]/).pop() || 'lecture.pdf';
  try {
    if (window.pywebview?.api?.save_file_copy) {
      const ok = await window.pywebview.api.save_file_copy(currentDoc);
      if (ok) {
        $('file-count').textContent = `Saved copy of ${fileName}`;
      }
    } else {
      // Safe blob download without top-level window navigation
      const res = await fetch(fileURL(currentDoc));
      const blob = await res.blob();
      const blobUrl = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = blobUrl;
      a.download = fileName;
      document.body.appendChild(a);
      a.click();
      a.remove();
      setTimeout(() => URL.revokeObjectURL(blobUrl), 10000);
      $('file-count').textContent = `Downloaded copy of ${fileName}`;
    }
  } catch (err) {
    console.error('Failed to save copy:', err);
  }
});

// =========================================================
// 2. POMODORO TIMER (ORIGINAL ACCURATE WALL-CLOCK LOGIC)
// =========================================================

const presets = { focus: 25, short: 5, long: 15 };
let mode = 'focus';
let remaining = 25 * 60;
let deadline = null;
let timerInterval = null;
let sessions = Number(localStorage.getItem('betterpesu-sessions') || 0);

const format = seconds => `${String(Math.floor(seconds / 60)).padStart(2, '0')}:${String(seconds % 60).padStart(2, '0')}`;

function updateTimerUI() {
  $('timer-small').textContent = format(remaining);
  $('timer-big').textContent = format(remaining);
  $('timer-status').textContent = deadline ? 'Ⅱ' : '▶';
  $('toggle-timer').textContent = deadline ? 'Ⅱ Pause' : '▶ Start';
  $('sessions').textContent = `${sessions} focus session${sessions === 1 ? '' : 's'} completed`;
}

function pause() {
  if (deadline) remaining = Math.max(0, Math.ceil((deadline - Date.now()) / 1000));
  deadline = null;
  clearInterval(timerInterval);
  timerInterval = null;
  updateTimerUI();
}

function tick() {
  if (!deadline) return;
  remaining = Math.max(0, Math.ceil((deadline - Date.now()) / 1000));
  if (remaining === 0) {
    pause();
    if (mode === 'focus') {
      sessions++;
      localStorage.setItem('betterpesu-sessions', String(sessions));
      // Log focus session to backend
      fetch('/api/study/session', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ mode: 'focus', duration_seconds: presets.focus * 60 })
      }).catch(console.error);

      if (window.pywebview?.api?.send_notification) {
        window.pywebview.api.send_notification('Pomodoro Completed! ✦', 'Great job! Time for a break.');
      }
    }
    updateTimerUI();
  } else {
    updateTimerUI();
  }
}

function setMode(nextMode) {
  pause();
  mode = nextMode;
  remaining = presets[mode] * 60;
  document.querySelectorAll('.mode').forEach(button => {
    button.classList.toggle('active', button.dataset.mode === mode);
  });
  updateTimerUI();
}

$('timer-pill')?.addEventListener('click', () => {
  $('timer-panel').classList.toggle('hidden');
});

$('toggle-timer')?.addEventListener('click', () => {
  if (deadline) {
    pause();
  } else {
    if (remaining <= 0) remaining = presets[mode] * 60;
    deadline = Date.now() + remaining * 1000;
    timerInterval = setInterval(tick, 250);
    updateTimerUI();
  }
});

$('reset-timer')?.addEventListener('click', () => setMode(mode));

document.querySelectorAll('.mode').forEach(button => {
  button.addEventListener('click', () => setMode(button.dataset.mode));
});

$('apply-minutes')?.addEventListener('click', () => {
  const minutes = Number($('custom-minutes').value);
  if (!Number.isInteger(minutes) || minutes < 1 || minutes > 180) {
    showToast('Choose a duration between 1 and 180 minutes.', 'error');
    return;
  }
  presets.focus = minutes;
  setMode('focus');
});

updateTimerUI();

// =========================================================
// 3. BOOKMARKS, RECENT & STATE PERSISTENCE
// =========================================================

let bookmarks = JSON.parse(localStorage.getItem('betterpesu-bookmarks') || '[]');
let recent = JSON.parse(localStorage.getItem('betterpesu-recent') || '[]');
const bookmarksMeta = new Map();
const recentMeta = new Map();

let stateSaveTimer = null;
function saveCurrentViewState() {
  if (!currentDoc) return;
  if (stateSaveTimer) clearTimeout(stateSaveTimer);
  stateSaveTimer = setTimeout(() => {
    const statePayload = {
      last_doc: currentDoc,
      last_title: $('document-title')?.textContent || '',
      last_breadcrumb: $('document-path')?.textContent || '',
      last_page: currentPdfPage || 1,
      active_tab: activeLibraryTab || 'library'
    };
    try { localStorage.setItem('betterpesu-state', JSON.stringify(statePayload)); } catch (_) {}
    fetch('/api/state', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(statePayload)
    }).catch(() => {});
  }, 350);
}

async function loadBookmarksAndRecent() {
  try {
    const [bmsRes, recRes] = await Promise.all([
      fetch('/api/bookmarks', { cache: 'no-store' }),
      fetch('/api/recent', { cache: 'no-store' })
    ]);
    if (bmsRes.ok) {
      const bmsData = await bmsRes.json();
      if (Array.isArray(bmsData.bookmarks)) {
        bookmarks = [];
        bookmarksMeta.clear();
        bmsData.bookmarks.forEach(bm => {
          bookmarks.push(bm.file_path);
          bookmarksMeta.set(bm.file_path, bm);
        });
        try { localStorage.setItem('betterpesu-bookmarks', JSON.stringify(bookmarks)); } catch (_) {}
      }
    }
    if (recRes.ok) {
      const recData = await recRes.json();
      if (Array.isArray(recData.recent)) {
        recent = [];
        recentMeta.clear();
        recData.recent.forEach(r => {
          recent.push(r.file_path);
          recentMeta.set(r.file_path, r);
        });
        try { localStorage.setItem('betterpesu-recent', JSON.stringify(recent)); } catch (_) {}
      }
    }
  } catch (err) {
    console.warn('Could not sync bookmarks/recent from backend:', err);
  }

  updateBookmarkButton();
  if (activeLibraryTab !== 'library') {
    renderPersonalSide();
  }
}

function indexCourses() {
  catalog.clear();
  const subjects = new Set();
  for (const [sem, subjectMap] of Object.entries(courses)) {
    for (const [key, subject] of Object.entries(subjectMap || {})) {
      const subjectTitle = subject.title || key;
      subjects.add(subjectTitle);
      for (const [unit, lectures] of Object.entries(subject.units || {})) {
        for (const lecture of lectures || []) {
          for (const file of lecture.files || []) {
            if (!String(file.name || '').toLowerCase().endsWith('.pdf')) continue;
            catalog.set(file.path, { file, title: file.name, breadcrumb: `${sem} / ${subjectTitle} / ${unit}` });
          }
        }
      }
    }
  }

  const select = $('assignment-subject');
  if (select) {
    select.replaceChildren(new Option('Choose subject', ''));
    for (const subject of [...subjects].sort()) select.add(new Option(subject, subject));
    select.add(new Option('Other', 'Other'));
  }
}

function updateBookmarkButton() {
  const button = $('bookmark-current');
  if (!button) return;
  button.classList.toggle('hidden', !currentDoc);
  button.textContent = bookmarks.includes(currentDoc) ? '★ Saved' : '☆ Save';
}

$('bookmark-current')?.addEventListener('click', async () => {
  if (!currentDoc) return;
  const wasBookmarked = bookmarks.includes(currentDoc);
  const action = wasBookmarked ? 'remove' : 'add';

  if (wasBookmarked) {
    bookmarks = bookmarks.filter(p => p !== currentDoc);
    bookmarksMeta.delete(currentDoc);
  } else {
    bookmarks = [currentDoc, ...bookmarks.filter(p => p !== currentDoc)];
    bookmarksMeta.set(currentDoc, {
      file_path: currentDoc,
      title: $('document-title')?.textContent || currentDoc,
      breadcrumb: $('document-path')?.textContent || '',
      page_number: currentPdfPage || 1
    });
  }

  try { localStorage.setItem('betterpesu-bookmarks', JSON.stringify(bookmarks)); } catch (_) {}
  updateBookmarkButton();
  if (activeLibraryTab === 'bookmarks') renderPersonalSide();

  try {
    const res = await fetch('/api/bookmarks', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        file_path: currentDoc,
        title: $('document-title')?.textContent || '',
        breadcrumb: $('document-path')?.textContent || '',
        page_number: currentPdfPage || 1,
        action: action
      })
    });
    const result = await res.json();
    if (result && result.bookmarked !== undefined) {
      if (result.bookmarked && !bookmarks.includes(currentDoc)) {
        bookmarks.unshift(currentDoc);
      } else if (!result.bookmarked && bookmarks.includes(currentDoc)) {
        bookmarks = bookmarks.filter(p => p !== currentDoc);
      }
      updateBookmarkButton();
      if (activeLibraryTab === 'bookmarks') renderPersonalSide();
    }
  } catch (err) {
    console.warn('Failed to persist bookmark to server:', err);
  }
});

function recordRecentFile(path, title, breadcrumb) {
  if (!path) return;
  recent = [path, ...recent.filter(p => p !== path)].slice(0, 30);
  recentMeta.set(path, {
    file_path: path,
    title: title || (catalog.get(path)?.title) || path,
    breadcrumb: breadcrumb || (catalog.get(path)?.breadcrumb) || '',
    last_page: currentPdfPage || 1
  });

  try { localStorage.setItem('betterpesu-recent', JSON.stringify(recent)); } catch (_) {}

  fetch('/api/recent', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      file_path: path,
      title: title || '',
      breadcrumb: breadcrumb || '',
      last_page: currentPdfPage || 1
    })
  }).catch(() => {});

  if (activeLibraryTab === 'recent') renderPersonalSide();
}

// --- Per-Page Slide Pins & Sticky Notes ---
const pageNotesMap = new Map(); // `${filePath.toLowerCase()}#${page}` -> note record

function pageNoteKey(path, page) {
  return `${String(path || '').toLowerCase()}#${Math.max(1, parseInt(page || 1, 10))}`;
}

async function loadPageNotes() {
  try {
    const res = await fetch('/api/page-notes', { cache: 'no-store' });
    if (!res.ok) return;
    const data = await res.json();
    pageNotesMap.clear();
    (data.notes || []).forEach(n => {
      if (n.pinned || (n.note_text || '').trim()) {
        pageNotesMap.set(pageNoteKey(n.file_path, n.page_number), n);
      }
    });
    syncCurrentPageNoteUI();
    if (activeLibraryTab === 'bookmarks') renderPersonalSide();
  } catch (_) {}
}

function getCurrentPageNoteRecord() {
  if (!currentDoc) return null;
  return pageNotesMap.get(pageNoteKey(currentDoc, currentPdfPage)) || null;
}

function syncCurrentPageNoteUI() {
  const rec = getCurrentPageNoteRecord();
  const isPinned = Boolean(rec?.pinned);
  const noteTxt = rec?.note_text || '';
  const hasNote = Boolean(noteTxt.trim());

  const pinBtn = $('btn-pin-page');
  if (pinBtn) {
    pinBtn.textContent = isPinned ? '📌 Pinned' : '📌 Pin';
    pinBtn.classList.toggle('pinned-active', isPinned);
  }
  const noteBtn = $('btn-page-note');
  if (noteBtn) {
    noteBtn.textContent = hasNote ? '📝 Note •' : '📝 Note';
    noteBtn.classList.toggle('pinned-active', hasNote);
  }
  const barPinBtn = $('btn-page-note-pin');
  if (barPinBtn) {
    barPinBtn.textContent = isPinned ? '📌 Pinned' : '📌 Pin Page';
    barPinBtn.classList.toggle('pinned-active', isPinned);
  }
  const lbl = $('page-note-label');
  if (lbl) lbl.textContent = `Page ${currentPdfPage} Note`;
  const inp = $('page-note-input');
  if (inp && document.activeElement !== inp) {
    inp.value = noteTxt;
  }
}

async function saveCurrentPageNote(nextPinned, nextText) {
  if (!currentDoc) return;
  const title = $('document-title')?.textContent || currentDoc.split(/[\\/]/).pop() || currentDoc;
  const crumb = $('document-path')?.textContent || '';
  try {
    const res = await fetch('/api/page-notes', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        file_path: currentDoc,
        page_number: currentPdfPage,
        pinned: Boolean(nextPinned),
        note_text: (nextText ?? '').trim(),
        title,
        breadcrumb: crumb
      })
    });
    const data = await res.json();
    const key = pageNoteKey(currentDoc, currentPdfPage);
    if (data.note && (data.note.pinned || (data.note.note_text || '').trim())) {
      pageNotesMap.set(key, data.note);
    } else {
      pageNotesMap.delete(key);
    }
    syncCurrentPageNoteUI();
    if (activeLibraryTab === 'bookmarks') renderPersonalSide();
  } catch (err) {
    showToast('Could not save page note.', 'error');
  }
}

$('btn-pin-page')?.addEventListener('click', async () => {
  const cur = getCurrentPageNoteRecord();
  await saveCurrentPageNote(!cur?.pinned, cur?.note_text || '');
  showToast(!cur?.pinned ? `Pinned Page ${currentPdfPage}.` : `Unpinned Page ${currentPdfPage}.`, 'success');
});

$('btn-page-note')?.addEventListener('click', () => {
  const bar = $('page-note-bar');
  if (!bar) return;
  const opening = bar.classList.contains('hidden');
  bar.classList.toggle('hidden', !opening);
  if (opening) {
    syncCurrentPageNoteUI();
    $('page-note-input')?.focus();
  }
});

$('btn-page-note-close')?.addEventListener('click', () => {
  $('page-note-bar')?.classList.add('hidden');
});

$('btn-page-note-pin')?.addEventListener('click', async () => {
  const cur = getCurrentPageNoteRecord();
  const txt = $('page-note-input')?.value ?? (cur?.note_text || '');
  await saveCurrentPageNote(!cur?.pinned, txt);
});

$('btn-page-note-save')?.addEventListener('click', async () => {
  const cur = getCurrentPageNoteRecord();
  const txt = $('page-note-input')?.value ?? '';
  await saveCurrentPageNote(Boolean(cur?.pinned || txt.trim()), txt);
  showToast(`Saved note for Page ${currentPdfPage}.`, 'success');
});

function renderPersonalSide() {
  const side = $('personal-side');
  if (!side) return;
  side.replaceChildren();
  const isBookmarks = activeLibraryTab === 'bookmarks';
  const paths = isBookmarks ? bookmarks : recent;

  let shown = 0;

  if (isBookmarks && pageNotesMap.size > 0) {
    const pinnedList = [...pageNotesMap.values()].filter(n => n.pinned || (n.note_text || '').trim());
    if (pinnedList.length) {
      const hdr = document.createElement('div');
      hdr.className = 'side-heading';
      hdr.style.margin = '4px 6px 6px';
      hdr.textContent = 'PINNED PAGES & NOTES';
      side.append(hdr);
      pinnedList.slice(0, 20).forEach(pn => {
        shown++;
        const lbl = `${pn.pinned ? '📌 ' : '📝 '}${pn.title || pn.file_path.split(/[\\/]/).pop()} · p.${pn.page_number}`;
        const b = createButton('nav-file', lbl, () => {
          openFile({ path: pn.file_path, name: pn.title }, pn.title || pn.file_path, pn.breadcrumb || '', b, pn.page_number || 1);
        });
        b.title = pn.note_text ? `${lbl}\n${pn.note_text}` : lbl;
        side.append(b);
      });
    }
  }

  for (const path of paths) {
    let entry = catalog.get(path);
    const meta = isBookmarks ? bookmarksMeta.get(path) : recentMeta.get(path);

    // Try normalized match in catalog
    if (!entry) {
      const cleanPath = path.replace(/^slides[\\/]/i, '').replace(/^[\\/]/, '');
      for (const [catPath, catEntry] of catalog.entries()) {
        const cleanCat = catPath.replace(/^slides[\\/]/i, '').replace(/^[\\/]/, '');
        if (cleanCat === cleanPath) {
          entry = catEntry;
          break;
        }
      }
    }

    const title = entry?.title || meta?.title || path.split(/[\\/]/).pop() || path;
    const breadcrumb = entry?.breadcrumb || meta?.breadcrumb || '';
    const fileObj = entry?.file || { path: path, name: title };
    const targetPage = meta?.page_number || meta?.last_page || 1;

    shown++;
    const b = createButton('nav-file', title, () => {
      openFile(fileObj, title, breadcrumb, b, targetPage);
    });
    b.title = `${title}${breadcrumb ? ' (' + breadcrumb + ')' : ''}`;
    side.append(b);
  }

  if (!shown) {
    const empty = document.createElement('div');
    empty.className = 'empty';
    empty.textContent = isBookmarks
      ? 'No saved PDFs yet. Open a PDF and tap ☆ Save.'
      : 'No recently viewed PDFs yet.';
    side.append(empty);
  }
}

function selectLibraryTab(tab) {
  activeLibraryTab = tab;
  $('tab-library')?.classList.toggle('active', tab === 'library');
  $('tab-bookmarks')?.classList.toggle('active', tab === 'bookmarks');
  $('tab-recent')?.classList.toggle('active', tab === 'recent');

  const isLib = tab === 'library';
  $('navigation').hidden = !isLib;
  $('search').parentElement.hidden = !isLib;
  $('personal-side').hidden = isLib;

  if (!isLib) renderPersonalSide();
  saveCurrentViewState();
}

async function restoreSavedState() {
  try {
    let saved = null;
    try {
      const local = localStorage.getItem('betterpesu-state');
      if (local) saved = JSON.parse(local);
    } catch (_) {}

    const res = await fetch('/api/state', { cache: 'no-store' });
    if (res.ok) {
      const serverState = await res.json();
      if (serverState && (serverState.last_doc || serverState.active_tab)) {
        saved = { ...saved, ...serverState };
      }
    }

    if (saved && saved.active_tab && saved.active_tab !== 'library') {
      selectLibraryTab(saved.active_tab);
    }

    if (saved && saved.last_doc) {
      let entry = catalog.get(saved.last_doc);
      if (!entry) {
        const cleanSaved = saved.last_doc.replace(/^slides[\\/]/i, '').replace(/^[\\/]/, '');
        for (const [cPath, cEntry] of catalog.entries()) {
          if (cPath.replace(/^slides[\\/]/i, '').replace(/^[\\/]/, '') === cleanSaved) {
            entry = cEntry;
            break;
          }
        }
      }
      const fileObj = entry?.file || { path: saved.last_doc, name: saved.last_title || 'Lecture PDF' };
      const title = saved.last_title || entry?.title || 'Lecture PDF';
      const crumb = saved.last_breadcrumb || entry?.breadcrumb || '';
      const page = saved.last_page || 1;
      await openFile(fileObj, title, crumb, null, page, { silentMissing: true });
    }
  } catch (err) {
    console.warn('Could not restore saved app state:', err);
  }
}

$('tab-library')?.addEventListener('click', () => selectLibraryTab('library'));
$('tab-bookmarks')?.addEventListener('click', () => selectLibraryTab('bookmarks'));
$('tab-recent')?.addEventListener('click', () => selectLibraryTab('recent'));

// =========================================================
// 4. MODULE NAVIGATION (STUDY, ATTENDANCE, TIMETABLE, ETC.)
// =========================================================

function switchModule(moduleName) {
  activeModule = moduleName;

  const views = {
    study: 'view-study-space',
    ai: 'view-ai',
    attendance: 'view-attendance',
    timetable: 'view-timetable',
    assignments: 'view-assignments',
    grades: 'view-grades',
    settings: 'view-settings'
  };

  Object.entries(views).forEach(([mod, viewId]) => {
    const el = $(viewId);
    if (el) {
      const isCurrent = (mod === moduleName);
      if (isCurrent) {
        el.classList.add('active');
        el.classList.remove('hidden');
      } else {
        el.classList.remove('active');
        el.classList.add('hidden');
      }
    }
  });

  document.querySelectorAll('.module-nav-btn').forEach(b => {
    b.classList.toggle('active', b.id === `tab-nav-${moduleName}`);
  });
  document.querySelectorAll('.nav-tab').forEach(b => {
    b.classList.toggle('active', b.dataset.view === moduleName);
  });

  if (moduleName === 'ai') loadAiWorkspace();
  if (moduleName === 'attendance') loadAttendanceHub();
  if (moduleName === 'timetable') loadTimetableDay(Number(document.querySelector('.tt-day-btn.active')?.dataset.day || 0));
  if (moduleName === 'assignments') loadAssignmentsList();
  if (moduleName === 'grades') loadGpaPredictor();
  if (moduleName === 'settings') {
    checkSystemAndAuth();
    loadAiSettings();
  }
}

document.querySelectorAll('.module-nav-btn').forEach(btn => {
  btn.addEventListener('click', () => {
    const mod = btn.id.replace('tab-nav-', '');
    switchModule(mod);
  });
});

document.querySelectorAll('.nav-tab').forEach(btn => {
  btn.addEventListener('click', () => {
    const mod = btn.dataset.view;
    switchModule(mod);
  });
});

// =========================================================
// 5. ATTENDANCE HUB
// =========================================================

let attendanceList = [];

async function loadAttendanceHub(semesterOverride) {
  const sem = semesterOverride !== undefined ? semesterOverride : ($('attendance-semester-select')?.value || '');
  try {
    const url = '/api/attendance' + (sem ? `?semester=${encodeURIComponent(sem)}` : '');
    const res = await fetch(url);
    const data = await res.json();
    attendanceList = data.records || [];
    renderAttendanceGrid();
  } catch (e) {
    console.error('Attendance fetch error:', e);
  }
}

$('attendance-semester-select')?.addEventListener('change', () => {
  loadAttendanceHub($('attendance-semester-select').value);
});

function renderAttendanceGrid() {
  const grid = $('attendance-cards-grid');
  grid.replaceChildren();

  // Compute overall semester statistics for top banner
  const totalAttended = attendanceList.reduce((acc, a) => acc + (a.attended || 0), 0);
  const totalConducted = attendanceList.reduce((acc, a) => acc + (a.conducted || 0), 0);
  const overallPct = totalConducted > 0 ? (totalAttended / totalConducted * 100).toFixed(1) : '0.0';
  const safeCount = attendanceList.filter(a => (a.current_percentage >= (a.target_percentage || 75))).length;
  const dangerCount = attendanceList.length - safeCount;

  if ($('att-overall-percentage')) $('att-overall-percentage').textContent = `${overallPct}%`;
  if ($('att-total-subjects')) $('att-total-subjects').textContent = String(attendanceList.length);
  if ($('att-safe-count')) $('att-safe-count').textContent = String(safeCount);
  if ($('att-danger-count')) $('att-danger-count').textContent = String(dangerCount);

  const badge = $('att-overall-badge');
  if (badge) {
    if (dangerCount > 0) {
      badge.textContent = `${dangerCount} SHORTAGE${dangerCount === 1 ? '' : 'S'}`;
      badge.className = 'att-status-pill danger';
    } else {
      badge.textContent = 'ELIGIBLE';
      badge.className = 'att-status-pill ok';
    }
  }

  if (!attendanceList.length) {
    grid.innerHTML = `
      <div class="empty" style="padding: 36px 20px; text-align: center; grid-column: 1 / -1; background: var(--bg-card); border-radius: 12px; border: 1px dashed var(--border);">
        <p style="margin-bottom: 14px; font-size: 15px; color: var(--text-primary); font-weight: 500;">No attendance records found for this semester.</p>
        <p class="subtle" style="margin-bottom: 20px; font-size: 13px;">Click "↻ Sync from PESU" to fetch your live courses and attendance, or add subjects manually.</p>
        <div style="display: flex; gap: 12px; justify-content: center; flex-wrap: wrap;">
          <button class="sync-button" style="width: auto; padding: 9px 18px;" onclick="openModal('modal-login')">Connect PESU Account</button>
          <button class="action" onclick="openModal('modal-attendance')">+ Add Subject Manually</button>
        </div>
      </div>
    `;
    return;
  }

  attendanceList.forEach(a => {
    const card = document.createElement('div');
    card.className = 'attendance-card glass';

    const targetPct = a.target_percentage || 75;
    const isSafe = (a.current_percentage >= targetPct);
    const statusClass = isSafe ? 'safe' : 'critical';
    const statusText = isSafe ? `SAFE (≥ ${targetPct}%)` : `SHORTAGE (< ${targetPct}%)`;

    const canBunk = a.classes_can_bunk;
    const needed = a.is_impossible_target ? `Cannot reach ${targetPct}%` : a.classes_needed;
    let advice = isSafe
      ? `✓ Safe to miss <strong>${canBunk}</strong> class${canBunk === 1 ? '' : 'es'}`
      : (a.is_impossible_target
          ? `⚠ Cannot reach ${targetPct}%`
          : `⚠ Need <strong>${needed}</strong> consecutive class${needed === 1 ? '' : 'es'} for ${targetPct}%`);

    card.innerHTML = `
      <div class="att-card-head">
        <div>
          <div class="att-title">${escapeHtml(a.subject_name)}</div>
          <div class="att-code">${escapeHtml(a.subject_code)}${a.semester ? ` · ${escapeHtml(a.semester)}` : ''}</div>
        </div>
        <span class="att-badge ${statusClass}">${statusText}</span>
      </div>
      <div class="att-stats-row">
        <div class="att-pct-large ${statusClass}">${a.current_percentage}%</div>
        <div class="att-status-text">${a.attended} / ${a.conducted} classes</div>
      </div>
      <div class="att-progress-track">
        <div class="att-progress-bar ${statusClass}" style="width: ${Math.min(100, a.current_percentage)}%"></div>
      </div>
      <div class="att-quick-row">
        <button class="att-quick-btn att-plus-btn" type="button" title="Mark +1 Attended">+1 Attend</button>
        <button class="att-quick-btn att-miss-btn" type="button" title="Mark +1 Missed">+1 Miss</button>
        <button class="att-quick-btn att-edit-btn" type="button" title="Edit subject values">✎ Edit</button>
        <button class="att-quick-btn att-sim-btn" type="button" title="Open What-If Simulator">🧮 Sim</button>
      </div>
      <div class="att-card-footer">
        <span>${advice}</span>
        <button class="action att-del-btn" style="padding: 2px 7px; font-size: 10px;" title="Delete subject">✕</button>
      </div>
    `;

    card.querySelector('.att-plus-btn')?.addEventListener('click', async e => {
      e.stopPropagation();
      await saveAttendanceRecord({
        subject_code: a.subject_code,
        subject_name: a.subject_name,
        attended: (a.attended || 0) + 1,
        conducted: (a.conducted || 0) + 1,
        target_percentage: targetPct,
        semester: a.semester || ''
      });
    });

    card.querySelector('.att-miss-btn')?.addEventListener('click', async e => {
      e.stopPropagation();
      await saveAttendanceRecord({
        subject_code: a.subject_code,
        subject_name: a.subject_name,
        attended: a.attended || 0,
        conducted: (a.conducted || 0) + 1,
        target_percentage: targetPct,
        semester: a.semester || ''
      });
    });

    card.querySelector('.att-edit-btn')?.addEventListener('click', e => {
      e.stopPropagation();
      openAttendanceEditModal(a);
    });

    card.querySelector('.att-sim-btn')?.addEventListener('click', e => {
      e.stopPropagation();
      openAttendanceSimModal(a);
    });

    card.querySelector('.att-del-btn')?.addEventListener('click', async (e) => {
      e.stopPropagation();
      if (await inAppConfirm(`Remove ${a.subject_code} from attendance?`, 'Remove Subject', 'Remove')) {
        await fetch(`/api/attendance/${encodeURIComponent(a.subject_code)}`, { method: 'DELETE' });
        await loadAttendanceHub();
        showToast(`Removed ${a.subject_code}`, 'info');
      }
    });

    grid.append(card);
  });
}

async function saveAttendanceRecord(payload) {
  await fetch('/api/attendance', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload)
  });
  await loadAttendanceHub();
}

function openAttendanceEditModal(record = null) {
  const heading = $('modal-att-heading');
  const codeEl = $('att-code');
  const semEl = $('att-semester');
  const titleEl = $('att-title');
  const attEl = $('att-attended');
  const condEl = $('att-conducted');
  const targetEl = $('att-target');
  if (record) {
    if (heading) heading.textContent = `Edit Attendance · ${record.subject_code}`;
    if (codeEl) codeEl.value = record.subject_code || '';
    if (semEl) semEl.value = record.semester || ($('attendance-semester-select')?.value || '');
    if (titleEl) titleEl.value = record.subject_name || '';
    if (attEl) attEl.value = record.attended ?? 0;
    if (condEl) condEl.value = record.conducted ?? 0;
    if (targetEl) targetEl.value = record.target_percentage ?? 75;
  } else {
    if (heading) heading.textContent = 'Add Subject Attendance';
    if (codeEl) codeEl.value = '';
    if (semEl) semEl.value = $('attendance-semester-select')?.value || '';
    if (titleEl) titleEl.value = '';
    if (attEl) attEl.value = 20;
    if (condEl) condEl.value = 25;
    if (targetEl) targetEl.value = 75;
  }
  openModal('modal-attendance');
}

function openAttendanceSimModal(record) {
  if ($('sim-att-title')) $('sim-att-title').textContent = `Simulator · ${record.subject_name || record.subject_code}`;
  if ($('sim-attended')) $('sim-attended').value = record.attended ?? 0;
  if ($('sim-conducted')) $('sim-conducted').value = record.conducted ?? 0;
  if ($('sim-future-attend')) $('sim-future-attend').value = 0;
  if ($('sim-future-bunk')) $('sim-future-bunk').value = 1;
  if ($('sim-target')) $('sim-target').value = record.target_percentage ?? 75;
  openModal('modal-att-sim');
  runAttendanceSimulation();
}

async function runAttendanceSimulation() {
  const box = $('sim-result-box');
  if (!box) return;
  const payload = {
    attended: Math.max(0, Number($('sim-attended')?.value || 0)),
    conducted: Math.max(0, Number($('sim-conducted')?.value || 0)),
    attend_count: Math.max(0, Number($('sim-future-attend')?.value || 0)),
    bunk_count: Math.max(0, Number($('sim-future-bunk')?.value || 0)),
    target_percentage: Math.max(1, Math.min(100, Number($('sim-target')?.value || 75)))
  };
  try {
    const res = await fetch('/api/attendance/simulate', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    });
    const data = await res.json();
    const a = data.analysis || {};
    const matrix = (data.bunk_matrix || []).map(m =>
      `Miss +${m.miss_count}: <strong>${m.projected_percentage}%</strong>`
    ).join(' · ');
    box.innerHTML = `
      <div style="font-size:13px; font-weight:600; color:var(--text-main);">
        Projected: <span style="color:${a.current_percentage >= payload.target_percentage ? 'var(--color-safe-text)' : 'var(--color-danger-text)'};">${a.current_percentage}%</span>
        (${a.attended} / ${a.conducted})
      </div>
      <div class="subtle" style="font-size:12px;">
        ${a.current_percentage >= payload.target_percentage
          ? `Safe to miss ${a.classes_can_bunk} more class(es) and stay ≥ ${payload.target_percentage}%.`
          : (a.is_impossible_target ? `Cannot reach ${payload.target_percentage}%.` : `Need ${a.classes_needed} consecutive class(es) to reach ${payload.target_percentage}%.`)}
      </div>
      ${matrix ? `<div class="subtle" style="font-size:11px; margin-top:4px;">If you miss more: ${matrix}</div>` : ''}
    `;
  } catch (err) {
    box.textContent = 'Could not simulate: ' + err.message;
  }
}

['sim-attended', 'sim-conducted', 'sim-future-attend', 'sim-future-bunk', 'sim-target'].forEach(id => {
  $(id)?.addEventListener('input', runAttendanceSimulation);
});

$('btn-sync-attendance')?.addEventListener('click', async () => {
  const btn = $('btn-sync-attendance');
  const semSelect = $('attendance-semester-select');
  const selectedSem = semSelect?.value || '';
  btn.disabled = true;
  btn.textContent = 'Syncing…';
  try {
    const res = await fetch('/api/attendance/sync', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ semester: selectedSem || null })
    });
    const result = await res.json();
    if (res.status === 401) {
      openModal('modal-login');
      throw new Error('Please sign in to PESU Academy first.');
    }
    if (!res.ok) throw new Error(result.error || 'Sync failed');
    await loadAttendanceHub(selectedSem);
    showToast(result.message || 'Attendance synced successfully.', 'success');
  } catch (e) {
    showToast(`Could not sync attendance: ${e.message}`, 'error');
  } finally {
    btn.disabled = false;
    btn.textContent = 'Sync from PESU';
  }
});

$('btn-manual-attendance')?.addEventListener('click', () => openAttendanceEditModal(null));
$('btn-export-attendance-csv')?.addEventListener('click', () => window.location.href = '/api/attendance/export');
$('btn-import-attendance-csv')?.addEventListener('click', () => openModal('modal-csv'));

$('form-attendance')?.addEventListener('submit', async e => {
  e.preventDefault();
  const payload = {
    subject_code: $('att-code').value.trim(),
    subject_name: $('att-title').value.trim(),
    semester: $('att-semester')?.value.trim() || '',
    attended: Number($('att-attended').value),
    conducted: Number($('att-conducted').value),
    target_percentage: Number($('att-target').value)
  };
  await saveAttendanceRecord(payload);
  closeModal('modal-attendance');
  e.target.reset();
});

$('btn-do-csv')?.addEventListener('click', async () => {
  const file = $('csv-file-input').files[0];
  if (!file) {
    showToast('Select a CSV file first.', 'error');
    return;
  }
  const text = await file.text();
  await fetch('/api/attendance/import', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ csv_content: text })
  });
  closeModal('modal-csv');
  loadAttendanceHub();
  showToast('Attendance CSV imported.', 'success');
});

// =========================================================
// 6. TIMETABLE
// =========================================================

document.querySelectorAll('.tt-day-btn').forEach(btn => {
  btn.addEventListener('click', () => {
    document.querySelectorAll('.tt-day-btn').forEach(b => b.classList.remove('active'));
    btn.classList.add('active');
    loadTimetableDay(Number(btn.dataset.day));
  });
});

function formatTimetablePeriod(t) {
  let rawName = (t.subject_name || '').replace(/^ttSubject[_&]*/i, '').trim();
  let code = (t.subject_code || '').trim();
  let name = rawName;

  const match = rawName.match(/^([A-Z0-9]{5,12})\s*[-–—:]\s*(.+)$/i);
  if (match) {
    code = match[1].trim();
    name = match[2].trim();
  }

  // Convert shouting all-caps into clean Title Case
  if (name.length > 3 && name === name.toUpperCase()) {
    const minorWords = new Set(["and", "for", "in", "of", "to", "the", "its", "with"]);
    const acronyms = new Set(["ai", "ml", "os", "dsa", "i", "ii", "iii", "iv"]);
    name = name.split(/\s+/).map(w => {
      const lower = w.toLowerCase();
      if (acronyms.has(lower)) return lower.toUpperCase();
      if (minorWords.has(lower)) return lower;
      return w.charAt(0).toUpperCase() + w.slice(1).toLowerCase();
    }).join(' ');
  }

  const cleanTime = (s) => (s || '').replace(/^(\d{1,2}:\d{2}):\d{2}(\s*[AP]M)?$/i, '$1$2').trim();
  const st = cleanTime(t.start_time);
  const et = cleanTime(t.end_time);
  const timeStr = (st && et) ? `${st} – ${et}` : (st || `Period ${t.period_number}`);

  return { ...t, subject_code: code, subject_name: name, time_display: timeStr };
}

async function loadTimetableDay(day) {
  const grid = $('timetable-display-grid');
  try {
    const res = await fetch(`/api/timetable?day=${day}`);
    const data = await res.json();
    grid.replaceChildren();

    if (!data.timetable || !data.timetable.length) {
      grid.innerHTML = '<div class="empty">No classes scheduled for this day. Click "↻ Sync Timetable from PESU" to load your schedule.</div>';
      return;
    }

    data.timetable.forEach((rawItem, idx) => {
      const t = formatTimetablePeriod(rawItem);
      const displayNum = idx + 1;
      const card = document.createElement('div');
      card.className = 'tt-card glass';
      card.innerHTML = `
        <div class="tt-card-head">
          <span class="tt-period-pill">PERIOD ${displayNum}</span>
          <div style="display:flex; align-items:center; gap:6px;">
            ${t.is_lab ? '<span class="tt-lab-badge">LAB</span>' : ''}
            <button class="action tt-edit-btn" type="button" style="padding:2px 6px; font-size:10px;" title="Edit period">✎</button>
            <button class="action tt-del-btn" type="button" style="padding:2px 6px; font-size:10px;" title="Delete period">✕</button>
          </div>
        </div>
        <div class="tt-card-body">
          <div class="tt-subject-title">${escapeHtml(t.subject_name)}</div>
          ${t.subject_code ? `<div class="tt-subject-code-sub">${escapeHtml(t.subject_code)}</div>` : ''}
        </div>
        <div class="tt-card-footer">
          <div class="tt-time-chip">⏱ ${escapeHtml(t.time_display)}</div>
          ${t.room ? `<div class="tt-room-chip">📍 ${escapeHtml(t.room)}</div>` : ''}
        </div>
      `;
      card.querySelector('.tt-edit-btn')?.addEventListener('click', () => openTimetableModal(rawItem));
      card.querySelector('.tt-del-btn')?.addEventListener('click', async () => {
        if (await inAppConfirm(`Delete Period ${displayNum} (${t.subject_name})?`, 'Delete Period', 'Delete')) {
          await fetch(`/api/timetable/${rawItem.id}`, { method: 'DELETE' });
          loadTimetableDay(day);
          showToast('Timetable period deleted.', 'info');
        }
      });
      grid.append(card);
    });
  } catch (e) {
    console.error('Timetable error:', e);
  }
}

function openTimetableModal(entry = null) {
  const activeDay = Number(document.querySelector('.tt-day-btn.active')?.dataset.day || 0);
  if ($('modal-tt-heading')) $('modal-tt-heading').textContent = entry ? 'Edit Timetable Period' : 'Add Timetable Period';
  if ($('tt-edit-id')) $('tt-edit-id').value = entry ? String(entry.id) : '';
  if ($('tt-day')) $('tt-day').value = String(entry ? entry.day_of_week : activeDay);
  if ($('tt-period')) $('tt-period').value = String(entry ? entry.period_number : 1);
  if ($('tt-code')) $('tt-code').value = entry?.subject_code || '';
  if ($('tt-name')) $('tt-name').value = entry?.subject_name || '';
  if ($('tt-start')) $('tt-start').value = entry?.start_time || '';
  if ($('tt-end')) $('tt-end').value = entry?.end_time || '';
  if ($('tt-room')) $('tt-room').value = entry?.room || '';
  if ($('tt-is-lab')) $('tt-is-lab').checked = Boolean(entry?.is_lab);
  openModal('modal-timetable');
}

$('btn-sync-timetable')?.addEventListener('click', async () => {
  const btn = $('btn-sync-timetable');
  btn.disabled = true;
  btn.textContent = 'Syncing…';
  try {
    const res = await fetch('/api/timetable/sync', { method: 'POST' });
    const data = await res.json();
    if (res.status === 401) {
      openModal('modal-login');
      throw new Error('Please sign in to PESU Academy first.');
    }
    if (!res.ok) throw new Error(data.error || 'Could not sync timetable');
    const day = Number(document.querySelector('.tt-day-btn.active')?.dataset.day || 0);
    await loadTimetableDay(day);
    showToast(data.message || 'Timetable synced successfully.', 'success');
  } catch (e) {
    showToast(`Timetable sync error: ${e.message}`, 'error');
  } finally {
    btn.disabled = false;
    btn.textContent = 'Sync Timetable';
  }
});

$('btn-add-period')?.addEventListener('click', () => openTimetableModal(null));

$('btn-clear-day-tt')?.addEventListener('click', async () => {
  const day = Number(document.querySelector('.tt-day-btn.active')?.dataset.day || 0);
  if (await inAppConfirm('Clear all periods for this day?', 'Clear Timetable Day', 'Clear Day')) {
    await fetch(`/api/timetable?day=${day}`, { method: 'DELETE' });
    loadTimetableDay(day);
    showToast('Cleared timetable periods for the day.', 'info');
  }
});

$('form-timetable')?.addEventListener('submit', async e => {
  e.preventDefault();
  const editId = $('tt-edit-id')?.value.trim();
  const day = Number($('tt-day')?.value || 0);
  const payload = {
    day_of_week: day,
    period_number: Number($('tt-period')?.value || 1),
    subject_code: $('tt-code')?.value.trim() || '',
    subject_name: $('tt-name')?.value.trim() || '',
    start_time: $('tt-start')?.value.trim() || '',
    end_time: $('tt-end')?.value.trim() || '',
    room: $('tt-room')?.value.trim() || '',
    is_lab: Boolean($('tt-is-lab')?.checked)
  };
  const url = editId ? `/api/timetable/${editId}` : '/api/timetable';
  const method = editId ? 'PUT' : 'POST';
  await fetch(url, {
    method,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload)
  });
  closeModal('modal-timetable');
  document.querySelectorAll('.tt-day-btn').forEach(b => {
    b.classList.toggle('active', Number(b.dataset.day) === day);
  });
  await loadTimetableDay(day);
});

// =========================================================
// 7. ASSIGNMENTS PLANNER
// =========================================================

let assignmentsList = [];

async function loadAssignmentsList() {
  try {
    const res = await fetch('/api/assignments');
    const data = await res.json();
    assignmentsList = data.assignments || [];
    renderAssignmentsList();
  } catch (e) {
    console.error('Assignments error:', e);
  }
}

function renderAssignmentsList(filter = 'all') {
  const container = $('assignment-list');
  container.replaceChildren();

  const filtered = assignmentsList.filter(a => {
    if (filter === 'pending') return a.status !== 'completed';
    if (filter === 'completed') return a.status === 'completed';
    return true;
  });

  if (!filtered.length) {
    container.innerHTML = '<div class="personal-muted">No assignments found.</div>';
    return;
  }

  filtered.forEach(a => {
    const row = document.createElement('div');
    row.className = 'personal-item';

    const check = document.createElement('input');
    check.type = 'checkbox';
    check.checked = a.status === 'completed';
    check.onchange = async () => {
      await fetch(`/api/assignments/${a.id}/toggle`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ completed: check.checked })
      });
      loadAssignmentsList();
    };

    const info = document.createElement('div');
    info.style.flex = '1';
    info.innerHTML = `
      <div class="${a.status === 'completed' ? 'assignment-done' : ''}">${escapeHtml(a.title)} <span class="badge-chip">${escapeHtml((a.priority || 'medium').toUpperCase())}</span></div>
      <div class="assignment-date ${a.status_class}">${escapeHtml(a.subject)} · ${escapeHtml(a.due_date)} · ${escapeHtml(a.status_label || 'Upcoming')}</div>
      ${a.notes ? `<div class="subtle" style="font-size:11px; margin-top:2px;">${escapeHtml(a.notes)}</div>` : ''}
    `;

    const editBtn = createButton('personal-button', '✎', () => {
      if ($('asg-edit-id')) $('asg-edit-id').value = a.id;
      if ($('asg-edit-title')) $('asg-edit-title').value = a.title || '';
      if ($('asg-edit-subject')) $('asg-edit-subject').value = a.subject || '';
      if ($('asg-edit-date')) $('asg-edit-date').value = a.due_date || '';
      if ($('asg-edit-priority')) $('asg-edit-priority').value = a.priority || 'medium';
      if ($('asg-edit-notes')) $('asg-edit-notes').value = a.notes || '';
      openModal('modal-assignment-edit');
    });

    const del = createButton('personal-button', '✕', async () => {
      await fetch(`/api/assignments/${a.id}`, { method: 'DELETE' });
      loadAssignmentsList();
    });

    row.append(check, info, editBtn, del);
    container.append(row);
  });
}

document.querySelectorAll('.asg-filter-btn').forEach(btn => {
  btn.addEventListener('click', () => {
    document.querySelectorAll('.asg-filter-btn').forEach(b => b.classList.remove('active'));
    btn.classList.add('active');
    renderAssignmentsList(btn.dataset.filter);
  });
});

$('assignment-form')?.addEventListener('submit', async e => {
  e.preventDefault();
  const payload = {
    title: $('assignment-title').value.trim(),
    subject: $('assignment-subject').value,
    due_date: $('assignment-date').value,
    priority: $('assignment-priority').value,
    notes: $('assignment-notes')?.value.trim() || ''
  };
  await fetch('/api/assignments', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload)
  });
  e.target.reset();
  loadAssignmentsList();
});

$('form-assignment-edit')?.addEventListener('submit', async e => {
  e.preventDefault();
  const id = $('asg-edit-id')?.value;
  if (!id) return;
  const payload = {
    title: $('asg-edit-title').value.trim(),
    subject: $('asg-edit-subject').value.trim(),
    due_date: $('asg-edit-date').value,
    priority: $('asg-edit-priority').value,
    notes: $('asg-edit-notes').value.trim()
  };
  await fetch(`/api/assignments/${encodeURIComponent(id)}`, {
    method: 'PUT',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload)
  });
  closeModal('modal-assignment-edit');
  loadAssignmentsList();
});

// =========================================================
// 8. GRADES & GPA PREDICTOR (ISA + ESA)
// =========================================================

let gpaCourseList = [];
let pastSemestersList = [];

function renderPastSemesterChips() {
  const chipsEl = $('cgpa-past-chips');
  if (!chipsEl) return;
  chipsEl.replaceChildren();
  pastSemestersList.forEach((p, idx) => {
    const chip = document.createElement('span');
    chip.className = 'cgpa-past-chip';
    chip.innerHTML = `${escapeHtml(p.semester)}: <strong>${Number(p.sgpa).toFixed(2)}</strong> · ${Number(p.credits)} Cr <button type="button" title="Remove">✕</button>`;
    chip.querySelector('button').addEventListener('click', async () => {
      pastSemestersList.splice(idx, 1);
      await savePastSemesters();
      renderPastSemesterChips();
      recalcGrandGpa();
    });
    chipsEl.appendChild(chip);
  });
}

async function savePastSemesters() {
  try {
    const res = await fetch('/api/grades/cgpa', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ past_semesters: pastSemestersList })
    });
    if (res.ok) {
      const data = await res.json();
      if (Array.isArray(data.past_semesters)) pastSemestersList = data.past_semesters;
    }
  } catch (_) {}
}

async function loadGpaPredictor(semesterOverride) {
  const sem = semesterOverride !== undefined ? semesterOverride : ($('gpa-semester-select')?.value || '');
  const container = $('gpa-subjects-container');
  if (!container) return;
  try {
    const url = '/api/grades/isa' + (sem ? `?semester=${encodeURIComponent(sem)}` : '');
    const [res, cgpaRes] = await Promise.all([fetch(url), fetch('/api/grades/cgpa')]);
    const data = await res.json();
    if (cgpaRes.ok) {
      const cgpaData = await cgpaRes.json();
      pastSemestersList = Array.isArray(cgpaData.past_semesters) ? cgpaData.past_semesters : [];
    }
    gpaCourseList = (data.marks && data.marks.length) ? data.marks : [];

    // Fallback courses if no records exist yet
    if (!gpaCourseList.length) {
      gpaCourseList = [
        { subject_code: 'UE25CS252A', subject_name: 'Data Structures and its Applications', credits: 4, isa1_score: 32, isa2_score: 35, assignment_score: 9, target_grade: 'S' },
        { subject_code: 'UE25CS242A', subject_name: 'Operating Systems', credits: 4, isa1_score: 30, isa2_score: 31, assignment_score: 8.5, target_grade: 'A' },
        { subject_code: 'UE25MA251A', subject_name: 'Mathematics III', credits: 4, isa1_score: 28, isa2_score: 33, assignment_score: 8, target_grade: 'A' }
      ];
    }
    renderPastSemesterChips();
    renderGpaCourseRows();
  } catch (e) {
    console.error('Failed to load GPA predictor:', e);
  }
}

function isCieSubject(name, code, isa1Max) {
  const n = String(name || '').toUpperCase();
  const c = String(code || '').toUpperCase();
  return c.startsWith('UZ') || /\bCIE\b/i.test(c) || /\bCIE\b/i.test(n) || n.includes('INNOVATION') || Number(isa1Max) === 45;
}

function calcRowCie(isa1, isa1Max, isa2, isa2Max, asg, asgMax) {
  // PESU Scheme: ISA 1 and ISA 2 contribute 20 marks each = 40 marks total.
  // Assignment/Lab contributes up to 10 marks. Total CIE = 50 marks.
  const m1 = Number(isa1Max) > 0 ? Number(isa1Max) : 40.0;
  const m2 = Number(isa2Max) > 0 ? Number(isa2Max) : m1;
  const ma = Number(asgMax) > 0 ? Number(asgMax) : 10.0;

  const s1 = (isa1 !== null && isa1 !== undefined && String(isa1).trim() !== '') ? Number(isa1) : 0;
  const s2 = (isa2 !== null && isa2 !== undefined && String(isa2).trim() !== '') ? Number(isa2) : 0;
  const sa = (asg !== null && asg !== undefined && String(asg).trim() !== '') ? Number(asg) : 0;

  const c1 = (Math.max(0, Math.min(m1, s1)) / m1) * 20.0;
  const c2 = (Math.max(0, Math.min(m2, s2)) / m2) * 20.0;
  const isaContrib = Math.min(40, c1 + c2);

  // Assignment contributes up to 10 marks
  const asgContrib = Math.min(10, (Math.max(0, Math.min(ma, sa)) / ma) * 10.0);

  return Math.min(50, Math.round((isaContrib + asgContrib) * 10) / 10);
}

function inferCreditsFromCode(subjectCode, fallback = 4) {
  const clean = String(subjectCode || '').toUpperCase().replace(/[^A-Z0-9]/g, '');
  const m = clean.match(/^[A-Z]{2,}\d{2}[A-Z]{2,4}(\d)(\d)(\d)[A-Z]*$/) || clean.match(/(\d)(\d)(\d)[A-Z]?$/);
  if (m) {
    const cr = Number(m[2]);
    if (cr >= 1 && cr <= 6) return cr;
  }
  return fallback;
}

function getGradeInfo(total) {
  if (total >= 90) return { grade: 'S', points: 10, cls: 'grade-s' };
  if (total >= 80) return { grade: 'A', points: 9, cls: 'grade-a' };
  if (total >= 70) return { grade: 'B', points: 8, cls: 'grade-b' };
  if (total >= 60) return { grade: 'C', points: 7, cls: 'grade-c' };
  if (total >= 50) return { grade: 'D', points: 6, cls: 'grade-d' };
  if (total >= 40) return { grade: 'E', points: 5, cls: 'grade-e' };
  return { grade: 'F', points: 0, cls: 'grade-f' };
}

let gpaSaveTimers = new Map();
let gpaPendingSaves = new Map();

function buildGpaSavePayload(card) {
  const code = (card.querySelector('.row-code')?.value || '').trim();
  const name = (card.querySelector('.row-name')?.value || 'Course').trim();
  const sem = $('gpa-semester-select')?.value || '';
  return {
    subject_code: code || name.replace(/[^A-Za-z0-9]+/g, '').slice(0, 12).toUpperCase() || 'COURSE',
    subject_name: name,
    semester: sem,
    credits: Number(card.querySelector('.row-cr')?.value || 4),
    isa1_score: Number(card.querySelector('.row-isa1')?.value || 0),
    isa1_max: Number(card.querySelector('.row-isa1-max')?.value || card.dataset.isa1Max || 40),
    isa1_weight: Number(card.querySelector('.row-isa1-weight')?.value ?? card.dataset.isa1Weight ?? 20),
    isa2_score: Number(card.querySelector('.row-isa2')?.value || 0),
    isa2_max: Number(card.querySelector('.row-isa2-max')?.value || card.dataset.isa2Max || 40),
    isa2_weight: Number(card.querySelector('.row-isa2-weight')?.value ?? card.dataset.isa2Weight ?? 20),
    assignment_score: Number(card.querySelector('.row-asg')?.value || 0),
    assignment_max: Number(card.querySelector('.row-asg-max')?.value || card.dataset.asgMax || 10),
    assignment_weight: Number(card.querySelector('.row-asg-weight')?.value ?? card.dataset.asgWeight ?? 10.0),
    project_or_lab: Number(card.querySelector('.row-lab')?.value || 0),
    project_max: Number(card.querySelector('.row-lab-max')?.value || card.dataset.labMax || 20),
    project_weight: Number(card.querySelector('.row-lab-weight')?.value ?? card.dataset.labWeight ?? 20.0),
    expected_esa: Number(card.querySelector('.row-esa')?.value || 0),
    esa_max: Number(card.querySelector('.row-esa-max')?.value || card.dataset.esaMax || 100),
    esa_weight: Number(card.querySelector('.row-esa-weight')?.value ?? card.dataset.esaWeight ?? 50.0),
    total_max: card.dataset.totalMaxManual === '1'
      ? Number(card.querySelector('.row-total-max')?.value || card.dataset.totalMax || 100)
      : 0,
    is_cie: card.dataset.isCie === '1'
  };
}

async function flushPendingGpaSaves() {
  const entries = Array.from(gpaPendingSaves.entries());
  for (const [key, timerCard] of entries) {
    if (gpaSaveTimers.has(key)) {
      clearTimeout(gpaSaveTimers.get(key));
      gpaSaveTimers.delete(key);
    }
    gpaPendingSaves.delete(key);
    try {
      await fetch('/api/grades/isa', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(buildGpaSavePayload(timerCard))
      });
    } catch (_) {}
  }
}

function scheduleSaveGpaCard(card) {
  const code = (card.querySelector('.row-code')?.value || '').trim();
  const name = (card.querySelector('.row-name')?.value || 'Course').trim();
  const key = code || `idx-${card.dataset.index || name}`;
  if (gpaSaveTimers.has(key)) clearTimeout(gpaSaveTimers.get(key));
  gpaPendingSaves.set(key, card);
  gpaSaveTimers.set(key, setTimeout(() => {
    gpaSaveTimers.delete(key);
    gpaPendingSaves.delete(key);
    const payload = buildGpaSavePayload(card);
    fetch('/api/grades/isa', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    }).catch(() => {});
  }, 450));
}

function renderGpaCourseRows() {
  const container = $('gpa-subjects-container');
  if (!container) return;
  container.replaceChildren();

  if (!gpaCourseList.length) {
    container.innerHTML = '<div class="empty">No courses in predictor. Click "+ Add Course" or "Fetch Marks from PESU".</div>';
    recalcGrandGpa();
    return;
  }

  gpaCourseList.forEach((course, index) => {
    const card = document.createElement('div');
    card.className = 'gpa-card attendance-card';
    card.dataset.index = index;

    const isCie = Boolean(course.is_cie) || isCieSubject(course.subject_name, course.subject_code, course.isa1_max);
    const rawCr = Number(course.credits);
    const credits = (course.source === 'manual' && rawCr >= 1 && rawCr <= 6)
      ? rawCr
      : inferCreditsFromCode(course.subject_code, (rawCr >= 1 && rawCr <= 6) ? rawCr : 4);
    const isFiveCr = credits === 5;

    const isa1Max = Number(course.isa1_max) > 0 ? Number(course.isa1_max) : (isCie ? 45.0 : 40.0);
    const isa2Max = Number(course.isa2_max) > 0 ? Number(course.isa2_max) : isa1Max;
    const asgMax = Number(course.assignment_max) > 0 ? Number(course.assignment_max) : 10.0;
    const labMax = Number(course.project_max) > 0 ? Number(course.project_max) : 20.0;
    const esaMax = Number(course.esa_max) > 0 ? Number(course.esa_max) : (isCie ? 50.0 : 100.0);

    let isa1Wt = course.isa1_weight !== undefined && course.isa1_weight !== null ? Number(course.isa1_weight) : 20;
    let isa2Wt = course.isa2_weight !== undefined && course.isa2_weight !== null ? Number(course.isa2_weight) : 20;
    let asgWt = course.assignment_weight !== undefined && course.assignment_weight !== null ? Number(course.assignment_weight) : 10.0;
    if (Math.abs(isa1Wt - 22.5) < 0.01 && Math.abs(isa2Wt - 22.5) < 0.01 && Math.abs(asgWt - 5.0) < 0.01) {
      asgWt = 10.0;
    }
    isa1Wt = (isa1Wt === 15) ? 15 : 20;
    isa2Wt = (isa2Wt === 15) ? 15 : 20;
    const labWt = course.project_weight !== undefined && course.project_weight !== null ? Number(course.project_weight) : 20.0;
    const esaWt = course.esa_weight !== undefined && course.esa_weight !== null ? Number(course.esa_weight) : 50.0;
    const sumWt = Math.round((isa1Wt + isa2Wt + asgWt + (isFiveCr ? labWt : 0) + esaWt) * 10) / 10;
    const savedTotalMax = Number(course.total_max);
    const hasManualTotal = Number.isFinite(savedTotalMax) && savedTotalMax > 0 && Math.abs(savedTotalMax - sumWt) > 0.01;
    const totalMaxVal = (Number.isFinite(savedTotalMax) && savedTotalMax > 0) ? savedTotalMax : (sumWt > 0 ? sumWt : 100.0);

    card.dataset.isCie = isCie ? '1' : '0';
    card.dataset.isa1Max = isa1Max;
    card.dataset.isa2Max = isa2Max;
    card.dataset.asgMax = asgMax;
    card.dataset.labMax = labMax;
    card.dataset.esaMax = esaMax;
    card.dataset.isa1Weight = isa1Wt;
    card.dataset.isa2Weight = isa2Wt;
    card.dataset.asgWeight = asgWt;
    card.dataset.labWeight = labWt;
    card.dataset.esaWeight = esaWt;
    card.dataset.totalMax = totalMaxVal;
    card.dataset.totalMaxManual = hasManualTotal ? '1' : '0';
    card.dataset.crManual = course.source === 'manual' ? '1' : '0';

    const rawIsa1 = (course.isa1_score !== null && course.isa1_score !== undefined && String(course.isa1_score).trim() !== '') ? Number(course.isa1_score) : 30;
    const isa1Val = Math.min(isa1Max, Math.max(0, rawIsa1));

    const rawIsa2 = (course.isa2_score !== null && course.isa2_score !== undefined && String(course.isa2_score).trim() !== '') ? Number(course.isa2_score) : (course.isa1_score ? Number(course.isa1_score) : 30);
    const isa2Val = Math.min(isa2Max, Math.max(0, rawIsa2));

    const rawAsg = (course.assignment_score !== null && course.assignment_score !== undefined && String(course.assignment_score).trim() !== '') ? Number(course.assignment_score) : 9.0;
    const asgVal = Math.min(asgMax, Math.max(0, rawAsg));

    const rawLab = (course.project_or_lab !== null && course.project_or_lab !== undefined && String(course.project_or_lab).trim() !== '') ? Number(course.project_or_lab) : 16.0;
    const labVal = Math.min(labMax, Math.max(0, rawLab));

    const rawEsa = (course.expected_esa !== null && course.expected_esa !== undefined && String(course.expected_esa).trim() !== '') ? Number(course.expected_esa) : (isCie ? 40 : 80);
    const esaVal = Math.min(esaMax, Math.max(0, rawEsa));

    const matchScheme = (w1, w2, wa, wlab, we, tm, crVal) => {
      if (crVal === 5 && w1 === 20 && w2 === 20 && wa === 10 && wlab === 20 && we === 50 && Math.abs(tm - 120) < 0.01) return '20,20,10,20,50,120';
      if (crVal === 5 && w1 === 15 && w2 === 15 && wa === 20 && wlab === 20 && we === 50 && Math.abs(tm - 120) < 0.01) return '15,15,20,20,50,120';
      if (crVal !== 5 && w1 === 20 && w2 === 20 && wa === 10 && we === 50 && Math.abs(tm - 100) < 0.01) return '20,20,10,0,50,100';
      if (crVal !== 5 && w1 === 15 && w2 === 15 && wa === 20 && we === 50 && Math.abs(tm - 100) < 0.01) return '15,15,20,0,50,100';
      return 'custom';
    };
    const activeScheme = matchScheme(isa1Wt, isa2Wt, asgWt, labWt, esaWt, totalMaxVal, credits);

    card.innerHTML = `
      <div class="gpa-card-head">
        <div style="flex: 1; min-width: 0;">
          <input class="gpa-card-title-input row-name" value="${escapeHtml(course.subject_name || 'Subject')}" placeholder="Course Title">
          <div style="display:flex; align-items:center; gap:6px; margin-top:2px;">
            <input class="gpa-card-code-input row-code" value="${escapeHtml(course.subject_code || '')}" placeholder="Course Code">
          </div>
        </div>
        <div style="display: flex; align-items: center; gap: 6px; flex-wrap: nowrap;">
          <select class="row-cr gpa-cr-select" title="Course Credits">
            <option value="1" ${credits === 1 ? 'selected' : ''}>1 Cr</option>
            <option value="2" ${credits === 2 ? 'selected' : ''}>2 Cr</option>
            <option value="3" ${credits === 3 ? 'selected' : ''}>3 Cr</option>
            <option value="4" ${credits === 4 ? 'selected' : ''}>4 Cr</option>
            <option value="5" ${credits === 5 ? 'selected' : ''}>5 Cr</option>
            <option value="6" ${credits === 6 ? 'selected' : ''}>6 Cr</option>
          </select>
          <select class="gpa-scheme-select row-scheme" title="Weightage scheme">
            <option value="20,20,10,0,50,100" ${activeScheme === '20,20,10,0,50,100' ? 'selected' : ''}>20/20/10</option>
            <option value="15,15,20,0,50,100" ${activeScheme === '15,15,20,0,50,100' ? 'selected' : ''}>15/15/20</option>
            <option value="20,20,10,20,50,120" ${activeScheme === '20,20,10,20,50,120' ? 'selected' : ''}>5-Cr 120m (20+10+20)</option>
            <option value="15,15,20,20,50,120" ${activeScheme === '15,15,20,20,50,120' ? 'selected' : ''}>5-Cr 120m (15+20+20)</option>
            <option value="custom" ${activeScheme === 'custom' ? 'selected' : ''}>Custom</option>
          </select>
          <div class="gpa-card-grade-badge row-badge grade-s">
            <span class="gpa-grade-letter">S</span>
            <span class="gpa-grade-points">10.0 GP</span>
          </div>
          <button class="action row-del-btn" title="Remove course" style="padding: 4px 7px; font-size: 11px;">✕</button>
        </div>
      </div>

      <div class="gpa-card-body">
        <!-- ISA 1 Group -->
        <div class="gpa-control-group">
          <div class="gpa-control-header">
            <span class="gpa-control-label">ISA 1</span>
            <div class="gpa-control-input-wrap">
              <input type="number" step="0.5" class="gpa-inline-input row-isa1" value="${isa1Val}" min="0" max="${isa1Max}">
              <span class="gpa-inline-denom">/</span>
              <input type="number" step="1" class="gpa-max-input row-isa1-max" value="${isa1Max}" min="1" max="200" title="ISA 1 Max Marks">
              <span class="gpa-reduce-arrow">→</span>
              <span class="gpa-earned-val row-isa1-contrib">0.0</span>
              <span class="gpa-inline-denom">/</span>
              <select class="gpa-weight-input row-isa1-weight" title="Reduce ISA 1 to">
                <option value="20" ${isa1Wt === 20 ? 'selected' : ''}>20</option>
                <option value="15" ${isa1Wt === 15 ? 'selected' : ''}>15</option>
              </select>
            </div>
          </div>
          <input type="range" class="gpa-range-slider row-isa1-slider" min="0" max="${isa1Max}" step="0.5" value="${isa1Val}">
        </div>

        <!-- ISA 2 Group -->
        <div class="gpa-control-group">
          <div class="gpa-control-header">
            <span class="gpa-control-label">ISA 2</span>
            <div class="gpa-control-input-wrap">
              <input type="number" step="0.5" class="gpa-inline-input row-isa2" value="${isa2Val}" min="0" max="${isa2Max}">
              <span class="gpa-inline-denom">/</span>
              <input type="number" step="1" class="gpa-max-input row-isa2-max" value="${isa2Max}" min="1" max="200" title="ISA 2 Max Marks">
              <span class="gpa-reduce-arrow">→</span>
              <span class="gpa-earned-val row-isa2-contrib">0.0</span>
              <span class="gpa-inline-denom">/</span>
              <select class="gpa-weight-input row-isa2-weight" title="Reduce ISA 2 to">
                <option value="20" ${isa2Wt === 20 ? 'selected' : ''}>20</option>
                <option value="15" ${isa2Wt === 15 ? 'selected' : ''}>15</option>
              </select>
            </div>
          </div>
          <input type="range" class="gpa-range-slider row-isa2-slider" min="0" max="${isa2Max}" step="0.5" value="${isa2Val}">
        </div>

        <!-- Assignment Group -->
        <div class="gpa-control-group">
          <div class="gpa-control-header">
            <span class="gpa-control-label row-asg-label">${isFiveCr ? 'Assignment' : 'Assignment / Lab'}</span>
            <div class="gpa-control-input-wrap">
              <input type="number" step="0.5" class="gpa-inline-input row-asg" value="${asgVal}" min="0" max="${asgMax}">
              <span class="gpa-inline-denom">/</span>
              <input type="number" step="1" class="gpa-max-input row-asg-max" value="${asgMax}" min="1" max="200" title="Assignment Max Marks">
              <span class="gpa-reduce-arrow">→</span>
              <span class="gpa-earned-val row-asg-contrib">0.0</span>
              <span class="gpa-inline-denom">/</span>
              <input type="number" step="0.5" class="gpa-weight-input row-asg-weight" value="${asgWt}" min="0" max="200" title="Reduce Assignment to">
            </div>
          </div>
        </div>

        <!-- Lab Marks Group (Only for 5-Credit Courses) -->
        <div class="gpa-control-group row-lab-group${isFiveCr ? '' : ' hidden'}">
          <div class="gpa-control-header">
            <span class="gpa-control-label">Lab Marks</span>
            <div class="gpa-control-input-wrap">
              <input type="number" step="0.5" class="gpa-inline-input row-lab" value="${labVal}" min="0" max="${labMax}">
              <span class="gpa-inline-denom">/</span>
              <input type="number" step="1" class="gpa-max-input row-lab-max" value="${labMax}" min="1" max="200" title="Lab Max Marks">
              <span class="gpa-reduce-arrow">→</span>
              <span class="gpa-earned-val row-lab-contrib">0.0</span>
              <span class="gpa-inline-denom">/</span>
              <input type="number" step="0.5" class="gpa-weight-input row-lab-weight" value="${labWt}" min="0" max="200" title="Reduce Lab to">
            </div>
          </div>
          <input type="range" class="gpa-range-slider row-lab-slider" min="0" max="${labMax}" step="0.5" value="${labVal}">
        </div>

        <!-- ESA Exam Group -->
        <div class="gpa-control-group esa-group">
          <div class="gpa-control-header">
            <span class="gpa-control-label row-esa-label">ESA Exam</span>
            <div class="gpa-control-input-wrap">
              <input type="number" step="1" class="gpa-inline-input row-esa" value="${esaVal}" min="0" max="${esaMax}">
              <span class="gpa-inline-denom">/</span>
              <input type="number" step="1" class="gpa-max-input row-esa-max" value="${esaMax}" min="1" max="200" title="ESA Max Marks">
              <span class="gpa-reduce-arrow">→</span>
              <span class="gpa-earned-val row-esa-contrib">0.0</span>
              <span class="gpa-inline-denom">/</span>
              <input type="number" step="0.5" class="gpa-weight-input row-esa-weight" value="${esaWt}" min="0" max="200" title="Reduce ESA to">
            </div>
          </div>
          <input type="range" class="gpa-range-slider row-esa-slider" min="0" max="${esaMax}" step="1" value="${esaVal}">
        </div>
      </div>

      <div class="att-progress-track">
        <div class="att-progress-bar row-progress-bar safe" style="width: 85%;"></div>
      </div>

      <div class="gpa-card-footer" style="flex-wrap:wrap; gap:6px;">
        <span>CIE: <strong class="row-cie-val">0.0</strong> / <span class="row-cie-max-wt">50</span></span>
        <span>ESA: <strong class="row-esa-val">0.0</strong> / <span class="row-esa-max-wt">50</span></span>
        <span style="display:inline-flex; align-items:center; gap:3px;">Total: <strong class="row-total-raw">0.0</strong> / <input type="number" step="1" class="gpa-total-max-input row-total-max" value="${totalMaxVal}" min="1" max="500" title="Total Max Marks (e.g. 100 or 120)"> <span class="subtle row-total-pct">(0%)</span></span>
        <span class="subtle row-target-hint" style="width:100%; font-size:11px;"></span>
      </div>
    `;

    const isa1Num = card.querySelector('.row-isa1');
    const isa1MaxIn = card.querySelector('.row-isa1-max');
    const isa1WtIn = card.querySelector('.row-isa1-weight');
    const isa1Slider = card.querySelector('.row-isa1-slider');
    const isa2Num = card.querySelector('.row-isa2');
    const isa2MaxIn = card.querySelector('.row-isa2-max');
    const isa2WtIn = card.querySelector('.row-isa2-weight');
    const isa2Slider = card.querySelector('.row-isa2-slider');
    const asgNum = card.querySelector('.row-asg');
    const asgMaxIn = card.querySelector('.row-asg-max');
    const asgWtIn = card.querySelector('.row-asg-weight');
    const labGroup = card.querySelector('.row-lab-group');
    const labNum = card.querySelector('.row-lab');
    const labMaxIn = card.querySelector('.row-lab-max');
    const labWtIn = card.querySelector('.row-lab-weight');
    const labSlider = card.querySelector('.row-lab-slider');
    const asgLabelEl = card.querySelector('.row-asg-label');
    const esaNum = card.querySelector('.row-esa');
    const esaMaxIn = card.querySelector('.row-esa-max');
    const esaWtIn = card.querySelector('.row-esa-weight');
    const esaSlider = card.querySelector('.row-esa-slider');
    const totalMaxIn = card.querySelector('.row-total-max');
    const schemeSelect = card.querySelector('.row-scheme');
    const crSelect = card.querySelector('.row-cr');
    const nameInput = card.querySelector('.row-name');
    const codeInput = card.querySelector('.row-code');

    const syncSchemeDropdown = () => {
      if (!schemeSelect) return;
      const w1 = Number(card.dataset.isa1Weight || 0);
      const w2 = Number(card.dataset.isa2Weight || 0);
      const wa = Number(card.dataset.asgWeight || 0);
      const wlab = Number(card.dataset.labWeight || 0);
      const we = Number(card.dataset.esaWeight || 0);
      const tm = Number(card.dataset.totalMax || 100);
      const crVal = Number(crSelect?.value || 4);
      schemeSelect.value = matchScheme(w1, w2, wa, wlab, we, tm, crVal);
    };

    const applyCreditLayout = nextCr => {
      const five = nextCr === 5;
      labGroup?.classList.toggle('hidden', !five);
      if (asgLabelEl) asgLabelEl.textContent = five ? 'Assignment' : 'Assignment / Lab';
      card.dataset.totalMaxManual = '0';
    };

    const onEdit = () => {
      updateRowCalculations(card);
      syncSchemeDropdown();
      scheduleSaveGpaCard(card);
    };

    if (schemeSelect) {
      schemeSelect.addEventListener('change', () => {
        if (schemeSelect.value === 'custom') return;
        const [w1, w2, wa, wlab, we, tm] = schemeSelect.value.split(',').map(Number);
        isa1WtIn.value = String(w1);
        isa2WtIn.value = String(w2);
        asgWtIn.value = String(wa);
        if (wlab > 0 && labWtIn) {
          labWtIn.value = String(wlab);
          card.dataset.labWeight = wlab;
        }
        esaWtIn.value = String(we);
        card.dataset.isa1Weight = w1;
        card.dataset.isa2Weight = w2;
        card.dataset.asgWeight = wa;
        card.dataset.esaWeight = we;
        card.dataset.totalMaxManual = '0';
        card.dataset.totalMax = tm;
        if (totalMaxIn) totalMaxIn.value = String(tm);
        onEdit();
      });
    }

    if (totalMaxIn) {
      totalMaxIn.addEventListener('input', () => {
        card.dataset.totalMaxManual = '1';
        card.dataset.totalMax = Math.max(1, Number(totalMaxIn.value) || 100);
        onEdit();
      });
    }

    isa1Slider.addEventListener('input', () => { isa1Num.value = isa1Slider.value; onEdit(); });
    isa1Num.addEventListener('input', () => { isa1Slider.value = isa1Num.value || '0'; onEdit(); });
    isa1MaxIn.addEventListener('input', () => {
      const m = Math.max(1, Number(isa1MaxIn.value) || 40);
      card.dataset.isa1Max = m;
      isa1Num.max = m;
      isa1Slider.max = m;
      onEdit();
    });
    isa1WtIn.addEventListener('change', () => {
      card.dataset.isa1Weight = (Number(isa1WtIn.value) === 15) ? 15 : 20;
      onEdit();
    });

    isa2Slider.addEventListener('input', () => { isa2Num.value = isa2Slider.value; onEdit(); });
    isa2Num.addEventListener('input', () => { isa2Slider.value = isa2Num.value || '0'; onEdit(); });
    isa2MaxIn.addEventListener('input', () => {
      const m = Math.max(1, Number(isa2MaxIn.value) || 40);
      card.dataset.isa2Max = m;
      isa2Num.max = m;
      isa2Slider.max = m;
      onEdit();
    });
    isa2WtIn.addEventListener('change', () => {
      card.dataset.isa2Weight = (Number(isa2WtIn.value) === 15) ? 15 : 20;
      onEdit();
    });

    asgNum.addEventListener('input', onEdit);
    asgMaxIn.addEventListener('input', () => {
      const m = Math.max(1, Number(asgMaxIn.value) || 10);
      card.dataset.asgMax = m;
      asgNum.max = m;
      onEdit();
    });
    asgWtIn.addEventListener('input', () => {
      card.dataset.asgWeight = Math.max(0, Number(asgWtIn.value) || 0);
      onEdit();
    });

    if (labSlider && labNum) {
      labSlider.addEventListener('input', () => { labNum.value = labSlider.value; onEdit(); });
      labNum.addEventListener('input', () => { labSlider.value = labNum.value || '0'; onEdit(); });
    }
    if (labMaxIn && labNum && labSlider) {
      labMaxIn.addEventListener('input', () => {
        const m = Math.max(1, Number(labMaxIn.value) || 20);
        card.dataset.labMax = m;
        labNum.max = m;
        labSlider.max = m;
        onEdit();
      });
    }
    labWtIn?.addEventListener('input', () => {
      card.dataset.labWeight = Math.max(0, Number(labWtIn.value) || 0);
      onEdit();
    });

    esaSlider.addEventListener('input', () => { esaNum.value = esaSlider.value; onEdit(); });
    esaNum.addEventListener('input', () => { esaSlider.value = esaNum.value || '0'; onEdit(); });
    esaMaxIn.addEventListener('input', () => {
      const m = Math.max(1, Number(esaMaxIn.value) || 100);
      card.dataset.esaMax = m;
      esaNum.max = m;
      esaSlider.max = m;
      onEdit();
    });
    esaWtIn.addEventListener('input', () => {
      card.dataset.esaWeight = Math.max(0, Number(esaWtIn.value) || 0);
      onEdit();
    });

    crSelect.addEventListener('change', () => {
      card.dataset.crManual = '1';
      applyCreditLayout(Number(crSelect.value) || 4);
      onEdit();
    });
    nameInput.addEventListener('input', onEdit);
    codeInput.addEventListener('input', () => {
      if (card.dataset.crManual !== '1') {
        const inferred = inferCreditsFromCode(codeInput.value, Number(crSelect.value) || 4);
        if (inferred !== Number(crSelect.value)) {
          crSelect.value = String(inferred);
          applyCreditLayout(inferred);
        }
      }
      onEdit();
    });

    card.querySelector('.row-del-btn').addEventListener('click', async () => {
      const cCode = codeInput.value.trim();
      const sem = $('gpa-semester-select')?.value || '';
      if (cCode) {
        fetch(`/api/grades/isa/${encodeURIComponent(cCode)}${sem ? `?semester=${encodeURIComponent(sem)}` : ''}`, { method: 'DELETE' }).catch(() => {});
      }
      card.remove();
      recalcGrandGpa();
    });

    container.append(card);
    updateRowCalculations(card, false);
  });

  recalcGrandGpa();
}

function updateRowCalculations(card, triggerGrand = true) {
  const isCie = card.dataset.isCie === '1';
  const cr = Number(card.querySelector('.row-cr')?.value) || 4;
  const isFiveCr = cr === 5;
  const isa1Max = Math.max(1, Number(card.querySelector('.row-isa1-max')?.value || card.dataset.isa1Max) || (isCie ? 45.0 : 40.0));
  const isa2Max = Math.max(1, Number(card.querySelector('.row-isa2-max')?.value || card.dataset.isa2Max) || isa1Max);
  const asgMax = Math.max(1, Number(card.querySelector('.row-asg-max')?.value || card.dataset.asgMax) || 10.0);
  const labMax = Math.max(1, Number(card.querySelector('.row-lab-max')?.value || card.dataset.labMax) || 20.0);
  const esaMax = Math.max(1, Number(card.querySelector('.row-esa-max')?.value || card.dataset.esaMax) || (isCie ? 50.0 : 100.0));

  const isa1Wt = Math.max(0, Number(card.querySelector('.row-isa1-weight')?.value ?? card.dataset.isa1Weight ?? 20));
  const isa2Wt = Math.max(0, Number(card.querySelector('.row-isa2-weight')?.value ?? card.dataset.isa2Weight ?? 20));
  const asgWt = Math.max(0, Number(card.querySelector('.row-asg-weight')?.value ?? card.dataset.asgWeight ?? 10.0));
  const labWt = Math.max(0, Number(card.querySelector('.row-lab-weight')?.value ?? card.dataset.labWeight ?? 20.0));
  const esaWt = Math.max(0, Number(card.querySelector('.row-esa-weight')?.value ?? card.dataset.esaWeight ?? 50.0));

  card.dataset.isa1Max = isa1Max;
  card.dataset.isa2Max = isa2Max;
  card.dataset.asgMax = asgMax;
  card.dataset.labMax = labMax;
  card.dataset.esaMax = esaMax;
  card.dataset.isa1Weight = isa1Wt;
  card.dataset.isa2Weight = isa2Wt;
  card.dataset.asgWeight = asgWt;
  card.dataset.labWeight = labWt;
  card.dataset.esaWeight = esaWt;

  const s1 = Math.max(0, Math.min(isa1Max, Number(card.querySelector('.row-isa1').value) || 0));
  const s2 = Math.max(0, Math.min(isa2Max, Number(card.querySelector('.row-isa2').value) || 0));
  const sa = Math.max(0, Math.min(asgMax, Number(card.querySelector('.row-asg').value) || 0));
  const slab = Math.max(0, Math.min(labMax, Number(card.querySelector('.row-lab')?.value) || 0));
  const se = Math.max(0, Math.min(esaMax, Number(card.querySelector('.row-esa').value) || 0));

  const c1 = Math.round(((s1 / isa1Max) * isa1Wt) * 10) / 10;
  const c2 = Math.round(((s2 / isa2Max) * isa2Wt) * 10) / 10;
  const ca = Math.round(((sa / asgMax) * asgWt) * 10) / 10;
  const clab = isFiveCr ? (Math.round(((slab / labMax) * labWt) * 10) / 10) : 0;
  const cieMaxWt = Math.round((isa1Wt + isa2Wt + asgWt + (isFiveCr ? labWt : 0)) * 10) / 10;
  const cie = Math.round((c1 + c2 + ca + clab) * 10) / 10;

  const c1Tag = card.querySelector('.row-isa1-contrib');
  if (c1Tag) c1Tag.textContent = c1.toFixed(1);
  const c2Tag = card.querySelector('.row-isa2-contrib');
  if (c2Tag) c2Tag.textContent = c2.toFixed(1);
  const caTag = card.querySelector('.row-asg-contrib');
  if (caTag) caTag.textContent = ca.toFixed(1);
  const clabTag = card.querySelector('.row-lab-contrib');
  if (clabTag) clabTag.textContent = clab.toFixed(1);

  const esaContrib = Math.round(((se / esaMax) * esaWt) * 10) / 10;
  const esaTag = card.querySelector('.row-esa-contrib');
  if (esaTag) esaTag.textContent = esaContrib.toFixed(1);

  const totalWt = Math.round((cieMaxWt + esaWt) * 10) / 10;
  const totalMaxInput = card.querySelector('.row-total-max');
  if (card.dataset.totalMaxManual !== '1') {
    const autoMax = totalWt > 0 ? totalWt : 100;
    card.dataset.totalMax = autoMax;
    if (totalMaxInput && document.activeElement !== totalMaxInput) {
      totalMaxInput.value = String(autoMax);
    }
  }
  const effectiveTotalMax = Math.max(1, Number(totalMaxInput?.value || card.dataset.totalMax) || totalWt || 100);
  card.dataset.totalMax = effectiveTotalMax;

  const rawTotal = Math.round((cie + esaContrib) * 10) / 10;
  const pct = effectiveTotalMax > 0
    ? Math.min(100, Math.max(0, Math.round(((rawTotal / effectiveTotalMax) * 100) * 10) / 10))
    : 0;
  const info = getGradeInfo(pct);

  const cieValEl = card.querySelector('.row-cie-val');
  if (cieValEl) cieValEl.textContent = cie.toFixed(1);
  const cieMaxEl = card.querySelector('.row-cie-max-wt');
  if (cieMaxEl) cieMaxEl.textContent = String(cieMaxWt);
  const esaValEl = card.querySelector('.row-esa-val');
  if (esaValEl) esaValEl.textContent = esaContrib.toFixed(1);
  const esaMaxEl = card.querySelector('.row-esa-max-wt');
  if (esaMaxEl) esaMaxEl.textContent = String(esaWt);
  const totalRawEl = card.querySelector('.row-total-raw');
  if (totalRawEl) totalRawEl.textContent = rawTotal.toFixed(1);
  const totalPctEl = card.querySelector('.row-total-pct');
  if (totalPctEl) totalPctEl.textContent = `(${pct.toFixed(1)}%)`;

  const targetHint = card.querySelector('.row-target-hint');
  if (targetHint) {
    if (esaWt > 0 && effectiveTotalMax > 0) {
      const calcNeed = threshold => Math.max(0, Math.ceil((((threshold / 100) * effectiveTotalMax - cie) / esaWt) * esaMax));
      const needS = calcNeed(90);
      const needA = calcNeed(80);
      const needB = calcNeed(70);
      const sTxt = needS <= esaMax ? `S: ${needS}` : 'S: —';
      const aTxt = needA <= esaMax ? `A: ${needA}` : 'A: —';
      const bTxt = needB <= esaMax ? `B: ${needB}` : 'B: —';
      targetHint.textContent = `ESA needed (/${esaMax}): ${sTxt} · ${aTxt} · ${bTxt}`;
    } else {
      targetHint.textContent = `Total max: ${effectiveTotalMax}`;
    }
  }

  // Update grade badge
  const badge = card.querySelector('.row-badge');
  if (badge) {
    badge.className = `gpa-card-grade-badge row-badge ${info.cls}`;
    const letterEl = badge.querySelector('.gpa-grade-letter');
    if (letterEl) letterEl.textContent = info.grade;
    const ptsEl = badge.querySelector('.gpa-grade-points');
    if (ptsEl) ptsEl.textContent = `${info.points.toFixed(1)} GP`;
    badge.dataset.grade = info.grade;
    badge.dataset.points = String(info.points);
  }

  // Update progress bar
  const pBar = card.querySelector('.row-progress-bar');
  if (pBar) {
    pBar.style.width = `${Math.min(100, pct)}%`;
    if (pct >= 70) {
      pBar.className = 'att-progress-bar row-progress-bar safe';
    } else if (pct >= 50) {
      pBar.className = 'att-progress-bar row-progress-bar warning';
    } else {
      pBar.className = 'att-progress-bar row-progress-bar critical';
    }
  }

  if (triggerGrand) {
    recalcGrandGpa();
  }
}

function recalcGrandGpa() {
  const container = $('gpa-subjects-container');
  if (!container) return;
  const cards = container.querySelectorAll('.gpa-card');
  let totalCredits = 0;
  let weightedPoints = 0;

  cards.forEach(c => {
    const cr = Number(c.querySelector('.row-cr')?.value) || 4;
    const badge = c.querySelector('.row-badge');
    const pctFallback = Number((c.querySelector('.row-total-pct')?.textContent || '').replace(/[^0-9.]/g, '')) || 0;
    const pts = (badge?.dataset.points !== undefined && badge?.dataset.points !== '') ? Number(badge.dataset.points) : getGradeInfo(pctFallback).points;
    totalCredits += cr;
    weightedPoints += (cr * pts);
  });

  const sgpaNum = totalCredits > 0 ? (weightedPoints / totalCredits) : 0;
  const sgpa = sgpaNum.toFixed(2);
  if ($('gpa-grand-score')) $('gpa-grand-score').textContent = sgpa;
  if ($('gpa-total-credits')) $('gpa-total-credits').textContent = String(totalCredits);

  const activeSem = ($('gpa-semester-select')?.value || '').trim().toLowerCase();
  let cgpaCredits = totalCredits;
  let cgpaWeighted = weightedPoints;
  let includedPastCount = 0;
  pastSemestersList.forEach(p => {
    const semKey = String(p.semester || '').trim().toLowerCase();
    if (activeSem && semKey === activeSem) return;
    const pCr = Number(p.credits) || 0;
    const pSg = Number(p.sgpa) || 0;
    if (pCr > 0) {
      cgpaCredits += pCr;
      cgpaWeighted += pCr * pSg;
      includedPastCount += 1;
    }
  });
  const cgpa = cgpaCredits > 0 ? (cgpaWeighted / cgpaCredits).toFixed(2) : sgpa;
  if ($('cgpa-grand-score')) $('cgpa-grand-score').textContent = cgpa;
  if ($('cgpa-total-credits')) $('cgpa-total-credits').textContent = String(cgpaCredits);

  if ($('gpa-insight-text')) {
    if (totalCredits === 0 && includedPastCount === 0) {
      $('gpa-insight-text').textContent = 'Add courses or past semesters to calculate predicted SGPA and cumulative CGPA.';
    } else {
      const numSgpa = Number(sgpa);
      let insight = '';
      if (numSgpa >= 9.0) insight = 'Outstanding! Projected Distinction with top honors.';
      else if (numSgpa >= 8.0) insight = 'Great performance! Solid First Class with Distinction.';
      else if (numSgpa >= 7.0) insight = 'Good standing! Consistent First Class performance.';
      else insight = 'Focus on high-weightage ESA subjects to boost your SGPA.';
      const pastNote = includedPastCount > 0 ? ` · Cumulative CGPA ${cgpa} across ${cgpaCredits} total credits` : '';
      $('gpa-insight-text').textContent = `${insight} (${weightedPoints.toFixed(1)} grade points over ${totalCredits} credits${pastNote}).`;
    }
  }
}

$('btn-toggle-past-sems')?.addEventListener('click', () => {
  $('cgpa-past-bar')?.classList.toggle('hidden');
});

$('form-add-past-sem')?.addEventListener('submit', async e => {
  e.preventDefault();
  const sem = ($('past-sem-name')?.value || '').trim();
  const sgpa = Number($('past-sem-sgpa')?.value || 0);
  const credits = Number($('past-sem-credits')?.value || 0);
  if (!sem || credits <= 0 || sgpa < 0 || sgpa > 10) return;
  const idx = pastSemestersList.findIndex(p => String(p.semester || '').trim().toLowerCase() === sem.toLowerCase());
  const entry = { semester: sem, sgpa: Number(sgpa.toFixed(2)), credits };
  if (idx >= 0) pastSemestersList[idx] = entry;
  else pastSemestersList.push(entry);
  e.target.reset();
  await savePastSemesters();
  renderPastSemesterChips();
  recalcGrandGpa();
});

// Wire up GPA section controls
$('btn-fetch-isa-marks')?.addEventListener('click', async () => {
  const btn = $('btn-fetch-isa-marks');
  const semSelect = $('gpa-semester-select');
  const selectedSem = semSelect?.value || '';
  btn.disabled = true;
  btn.textContent = 'Fetching…';
  try {
    await flushPendingGpaSaves();
    const res = await fetch('/api/grades/isa/sync', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ semester: selectedSem || null })
    });
    const data = await res.json();
    if (res.status === 401) {
      openModal('modal-login');
      throw new Error('Please sign in to PESU Academy first.');
    }
    if (!res.ok) throw new Error(data.error || 'Failed to fetch marks');
    showToast(data.message || 'ISA marks fetched successfully.', 'success');
    await loadGpaPredictor(selectedSem);
  } catch (e) {
    showToast(`Could not fetch ISA marks: ${e.message}`, 'error');
  } finally {
    btn.disabled = false;
    btn.textContent = 'Fetch Marks from PESU';
  }
});

$('btn-add-gpa-course')?.addEventListener('click', () => {
  const container = $('gpa-subjects-container');
  if (!container) return;
  if (container.querySelector('.empty')) container.replaceChildren();

  const newCourse = {
    subject_code: '',
    subject_name: 'New Course',
    credits: 4,
    isa1_score: 30,
    isa1_max: 40.0,
    isa1_weight: 20,
    isa2_score: 30,
    isa2_max: 40.0,
    isa2_weight: 20,
    assignment_score: 8,
    assignment_max: 10.0,
    assignment_weight: 10.0,
    target_grade: 'A',
    expected_esa: '',
    esa_max: 100.0,
    esa_weight: 50.0
  };
  gpaCourseList.push(newCourse);
  renderGpaCourseRows();
});

$('gpa-semester-select')?.addEventListener('change', () => {
  loadGpaPredictor($('gpa-semester-select').value);
});

// =========================================================
// 9. SETTINGS & SYSTEM STATUS & THEMES
// =========================================================

const THEME_NAMES = {
  dark: 'Pure Black',
  light: 'Minimal Light',
  midnight: 'Midnight Blue',
  nord: 'Nord Frost',
  forest: 'Evergreen',
  sepia: 'Warm Paper'
};

function applyTheme(themeId) {
  const validTheme = THEME_NAMES[themeId] ? themeId : 'dark';
  document.documentElement.setAttribute('data-theme', validTheme);
  try { localStorage.setItem('betterpesu-theme', validTheme); } catch (_) {}
  document.querySelectorAll('.theme-tile').forEach(t => {
    t.classList.toggle('active', t.dataset.themeId === validTheme);
  });
  const nameEl = $('current-theme-name');
  if (nameEl) nameEl.textContent = THEME_NAMES[validTheme];
}

// Attach theme events
document.querySelectorAll('.theme-tile').forEach(tile => {
  tile.addEventListener('click', () => {
    applyTheme(tile.dataset.themeId);
  });
});

// Initialize theme immediately
try {
  const savedTheme = localStorage.getItem('betterpesu-theme') || 'dark';
  applyTheme(savedTheme);
} catch (_) {
  applyTheme('dark');
}

async function checkSystemAndAuth() {
  try {
    const statusRes = await fetch('/api/system/status');
    const statusData = await statusRes.json();
    $('settings-data-path').textContent = statusData.data_directory;

    const loBadge = $('settings-lo-badge');
    if (statusData.libreoffice_available) {
      loBadge.textContent = 'Installed (Ready)';
      loBadge.style.color = '#34d399';
    } else {
      loBadge.textContent = 'Not Found';
      loBadge.style.color = '#f87171';
    }

    const authRes = await fetch('/api/auth/status');
    const authData = await authRes.json();

    const profCard = $('settings-profile-card');
    const loginBtn = $('btn-login-modal');
    const logoutBtn = $('btn-logout');
    const globalLoginBtn = $('btn-global-login');
    const userBadge = $('nav-user-badge');
    const userNameSpan = $('nav-user-name');
    const sideAuthBtn = $('sidebar-auth-btn');
    const authBadge = $('settings-auth-status-badge');

    const isAuthenticated = Boolean(authData.authenticated);

    if (authData.profile?.name) {
      const p = authData.profile;
      if (authBadge) {
        if (isAuthenticated) {
          authBadge.textContent = 'Connected';
          authBadge.style.color = '#34d399';
          authBadge.style.borderColor = 'rgba(52, 211, 153, 0.3)';
          authBadge.style.background = 'rgba(52, 211, 153, 0.15)';
        } else {
          authBadge.textContent = 'Session Expired';
          authBadge.style.color = '#fbbf24';
          authBadge.style.borderColor = 'rgba(251, 191, 36, 0.35)';
          authBadge.style.background = 'rgba(251, 191, 36, 0.15)';
        }
      }
      $('sidebar-student-name').textContent = isAuthenticated ? p.name : `${p.name} (Offline)`;
      if (userNameSpan) userNameSpan.textContent = p.name.split(' ')[0] || p.name;
      if (userBadge) userBadge.classList.toggle('hidden', !isAuthenticated);
      if (globalLoginBtn) globalLoginBtn.classList.toggle('hidden', isAuthenticated);
      if (sideAuthBtn) {
        if (isAuthenticated) {
          sideAuthBtn.textContent = 'Log Out';
          sideAuthBtn.onclick = doLogout;
        } else {
          sideAuthBtn.textContent = 'Reconnect';
          sideAuthBtn.onclick = () => openModal('modal-login');
        }
      }

      const cleanSrn = (p.srn || '').replace(/^(?:SRN\s*:\s*|Roll\s*:\s*)/i, '').trim() || '–';
      const cleanSemester = (p.semester && p.semester !== '–' && p.semester !== '-') ? p.semester : 'Sem-3';
      const cleanBranch = (p.branch && p.branch !== '–' && p.branch !== 'Engineering') ? p.branch : 'Computer Science and Engineering';
      const cleanCampus = (p.campus && p.campus !== 'PES University') ? p.campus : 'PES University (Ring Road)';
      const hasPrn = !!(p.prn && p.prn.trim());

      profCard.innerHTML = `
        <div style="display: flex; align-items: center; justify-content: space-between; gap: 12px; flex-wrap: wrap;">
          <div style="display: flex; align-items: center; gap: 8px;">
            <div id="profile-name-text" style="font-size: 15px; font-weight: 700; color: var(--text-main);">${escapeHtml(p.name)}</div>
            <button class="action" id="btn-edit-name" style="padding: 1px 7px; font-size: 10px;" title="Edit display name">Edit Name</button>
          </div>
          ${isAuthenticated
            ? '<span class="badge-safe">Active Session</span>'
            : '<span class="badge-safe" style="color:#fbbf24; border-color:rgba(251,191,36,0.35); background:rgba(251,191,36,0.12);">Session Expired — Reconnect</span>'}
        </div>
        <div class="profile-card-grid">
          <div class="profile-meta-item">
            <span class="profile-meta-label">SRN / Roll</span>
            <span class="profile-meta-val">${escapeHtml(cleanSrn)}</span>
          </div>
          <div class="profile-meta-item">
            <span class="profile-meta-label">PRN</span>
            <div style="display: flex; align-items: center; gap: 6px;">
              <span class="profile-meta-val" id="profile-prn-display" style="${hasPrn ? '' : 'color: var(--text-dim);'}">${escapeHtml(hasPrn ? p.prn : 'Not Set')}</span>
              <button class="action" id="btn-toggle-prn-input" style="padding: 1px 7px; font-size: 10px;">${hasPrn ? 'Edit' : '+ Add'}</button>
            </div>
            <div id="profile-prn-edit-row" class="hidden" style="display: flex; gap: 6px; margin-top: 5px;">
              <input type="text" id="profile-prn-input" placeholder="e.g. PES1202300468" value="${escapeHtml(p.prn || '')}" style="padding: 3px 6px; font-size: 12px; width: 130px; background: rgba(0,0,0,0.3); border: 1px solid var(--border-glass); border-radius: 4px; color: var(--text-main);">
              <button class="sync-button" id="btn-save-prn" style="padding: 3px 8px; font-size: 11px;">Save</button>
            </div>
          </div>
          <div class="profile-meta-item">
            <span class="profile-meta-label">Program & Branch</span>
            <span class="profile-meta-val">${escapeHtml(cleanBranch)}</span>
          </div>
          <div class="profile-meta-item">
            <span class="profile-meta-label">Current Semester</span>
            <span class="profile-meta-val">${escapeHtml(cleanSemester)}</span>
          </div>
          <div class="profile-meta-item">
            <span class="profile-meta-label">Campus</span>
            <span class="profile-meta-val">${escapeHtml(cleanCampus)}</span>
          </div>
        </div>
      `;

      // PRN edit toggle & save
      const prnToggleBtn = $('btn-toggle-prn-input');
      const prnEditRow = $('profile-prn-edit-row');
      const prnInput = $('profile-prn-input');
      const prnSaveBtn = $('btn-save-prn');

      prnToggleBtn?.addEventListener('click', () => {
        prnEditRow?.classList.toggle('hidden');
        if (prnEditRow && !prnEditRow.classList.contains('hidden')) {
          prnInput?.focus();
        }
      });

      const savePrnFn = async () => {
        const val = prnInput?.value.trim() || '';
        try {
          const res = await fetch('/api/auth/profile', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ prn: val })
          });
          if (res.ok) {
            checkSystemAndAuth();
          }
        } catch (e) {
          console.error('Failed to save PRN:', e);
        }
      };

      prnSaveBtn?.addEventListener('click', savePrnFn);
      prnInput?.addEventListener('keydown', (e) => {
        if (e.key === 'Enter') savePrnFn();
      });

      // Name edit toggle & save
      $('btn-edit-name')?.addEventListener('click', async () => {
        const newName = prompt('Enter your student display name:', p.name);
        if (newName && newName.trim() && newName.trim() !== p.name) {
          try {
            await fetch('/api/auth/profile', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ name: newName.trim() })
            });
            checkSystemAndAuth();
          } catch (e) {
            console.error('Failed to update name:', e);
          }
        }
      });
      if (isAuthenticated) {
        loginBtn.classList.add('hidden');
        logoutBtn.classList.remove('hidden');
      } else {
        loginBtn.textContent = 'Reconnect Account';
        loginBtn.classList.remove('hidden');
        logoutBtn.classList.remove('hidden');
      }
    } else {
      if (authBadge) {
        authBadge.textContent = 'Not Connected';
        authBadge.style.color = '#f87171';
        authBadge.style.borderColor = 'rgba(239, 68, 68, 0.3)';
        authBadge.style.background = 'rgba(239, 68, 68, 0.15)';
      }
      $('sidebar-student-name').textContent = 'PESU Student';
      if (userBadge) userBadge.classList.add('hidden');
      if (globalLoginBtn) globalLoginBtn.classList.remove('hidden');
      if (sideAuthBtn) {
        sideAuthBtn.textContent = 'Connect';
        sideAuthBtn.onclick = () => openModal('modal-login');
      }
      profCard.innerHTML = `
        <div style="display:flex; flex-direction:column; gap:6px;">
          <div style="font-weight:600; color:var(--text-main);">No Account Connected</div>
          <p class="subtle" style="margin:0;">Connect your student account to sync semester slides, view attendance history, timetable, and CIE/ISA marks directly.</p>
        </div>
      `;
      loginBtn.textContent = 'Connect Account';
      loginBtn.classList.remove('hidden');
      logoutBtn.classList.add('hidden');
    }
  } catch (e) {
    console.error('Settings check error:', e);
  }
}

$('btn-edit-profile-modal')?.addEventListener('click', async () => {
  try {
    const res = await fetch('/api/auth/profile');
    const p = await res.json();
    if ($('prof-edit-name')) $('prof-edit-name').value = p.name || '';
    if ($('prof-edit-srn')) $('prof-edit-srn').value = p.srn || '';
    if ($('prof-edit-prn')) $('prof-edit-prn').value = p.prn || '';
    if ($('prof-edit-semester')) $('prof-edit-semester').value = p.semester || '';
    if ($('prof-edit-section')) $('prof-edit-section').value = p.section || '';
    if ($('prof-edit-branch')) $('prof-edit-branch').value = p.branch || '';
    if ($('prof-edit-campus')) $('prof-edit-campus').value = p.campus || '';
    if ($('prof-edit-email')) $('prof-edit-email').value = p.email || '';
  } catch (_) {}
  openModal('modal-profile');
});

$('form-profile')?.addEventListener('submit', async e => {
  e.preventDefault();
  const payload = {
    name: $('prof-edit-name')?.value.trim() || '',
    srn: $('prof-edit-srn')?.value.trim() || '',
    prn: $('prof-edit-prn')?.value.trim() || '',
    semester: $('prof-edit-semester')?.value.trim() || '',
    section: $('prof-edit-section')?.value.trim() || '',
    branch: $('prof-edit-branch')?.value.trim() || '',
    campus: $('prof-edit-campus')?.value.trim() || '',
    email: $('prof-edit-email')?.value.trim() || ''
  };
  await fetch('/api/auth/profile', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload)
  });
  closeModal('modal-profile');
  await checkSystemAndAuth();
});

$('btn-sync-all-settings')?.addEventListener('click', async () => {
  const btn = $('btn-sync-all-settings');
  const oldText = btn.textContent;
  btn.disabled = true;
  btn.textContent = '↻ Syncing All Academic Data…';
  try {
    const responses = await Promise.all([
      fetch('/api/attendance/sync', { method: 'POST' }),
      fetch('/api/timetable/sync', { method: 'POST' }),
      fetch('/api/grades/isa/sync', { method: 'POST' })
    ]);
    if (responses.some(r => r.status === 401)) {
      openModal('modal-login');
      throw new Error('Please sign in to PESU Academy to sync your academic data.');
    }
    const failed = [];
    for (const r of responses) {
      if (!r.ok) {
        const body = await r.json().catch(() => ({}));
        failed.push(body.error || `HTTP ${r.status}`);
      }
    }
    await loadAttendanceHub();
    const activeDay = Number(document.querySelector('.tt-day-btn.active')?.dataset.day || 0);
    await loadTimetableDay(activeDay);
    await loadGpaPredictor();
    if (failed.length) {
      throw new Error(failed.join('; '));
    }
    showToast('Academic sync complete. Attendance, timetable, and marks are refreshed.', 'success');
  } catch (err) {
    showToast('Sync error: ' + (err.message || 'Failed'), 'error');
  } finally {
    btn.disabled = false;
    btn.textContent = oldText;
  }
});

$('btn-open-folder')?.addEventListener('click', () => {
  if (window.pywebview?.api?.open_slides_folder) {
    window.pywebview.api.open_slides_folder();
  } else {
    showToast('Data folder: ' + $('settings-data-path').textContent, 'info');
  }
});

$('btn-merge-all-units')?.addEventListener('click', async () => {
  const btn = $('btn-merge-all-units');
  const originalText = btn.textContent;
  btn.disabled = true;
  btn.textContent = 'Combining…';
  try {
    const res = await fetch('/api/slides/merge-units', { method: 'POST' });
    const data = await res.json();
    showToast(data.message || 'Successfully combined unit PDFs.', 'success');
    await loadCourses();
  } catch (err) {
    console.error('Failed to merge unit PDFs:', err);
    showToast('Error combining unit PDFs: ' + err.message, 'error');
  } finally {
    btn.disabled = false;
    btn.textContent = originalText;
  }
});

async function doLogout() {
  if (await inAppConfirm('Log out and clear session cookies?', 'Log Out', 'Log Out')) {
    await fetch('/api/auth/logout', { method: 'POST' });
    await checkSystemAndAuth();
    await updateSemesterOptions();
    await loadAttendanceHub();
    showToast('Logged out.', 'info');
  }
}

$('btn-global-login')?.addEventListener('click', () => openModal('modal-login'));
$('btn-quick-logout')?.addEventListener('click', doLogout);
$('btn-login-modal')?.addEventListener('click', () => openModal('modal-login'));
$('btn-logout')?.addEventListener('click', doLogout);

let loginAwaitingOtp = false;

function resetLoginModalState() {
  loginAwaitingOtp = false;
  $('login-credentials-section')?.classList.remove('hidden');
  $('login-otp-section')?.classList.add('hidden');
  if ($('login-username')) $('login-username').required = true;
  if ($('login-password')) $('login-password').required = true;
  if ($('login-otp')) {
    $('login-otp').required = false;
    $('login-otp').value = '';
  }
  $('login-error')?.classList.add('hidden');
  if ($('btn-do-login')) $('btn-do-login').textContent = 'Log In';
}

function enterLoginOtpState(message) {
  loginAwaitingOtp = true;
  $('login-credentials-section')?.classList.add('hidden');
  $('login-otp-section')?.classList.remove('hidden');
  if ($('login-username')) $('login-username').required = false;
  if ($('login-password')) $('login-password').required = false;
  if ($('login-otp')) {
    $('login-otp').required = true;
    $('login-otp').value = '';
    $('login-otp').focus();
  }
  if ($('login-otp-info') && message) {
    $('login-otp-info').textContent = message;
  }
  if ($('btn-do-login')) $('btn-do-login').textContent = 'Verify OTP';
}

async function completeLoginSuccess() {
  closeModal('modal-login');
  resetLoginModalState();
  await checkSystemAndAuth();
  await updateSemesterOptions();
  try {
    await fetch('/api/attendance/sync', { method: 'POST' });
    await fetch('/api/timetable/sync', { method: 'POST' });
    await fetch('/api/grades/isa/sync', { method: 'POST' });
    await loadAttendanceHub();
    const activeDay = Number(document.querySelector('.tt-day-btn.active')?.dataset.day || 0);
    await loadTimetableDay(activeDay);
    await loadGpaPredictor();
  } catch (_) {}
  showToast('Logged in successfully. Profile, timetable, and attendance connected.', 'success');
}

$('btn-resend-otp')?.addEventListener('click', async () => {
  const btn = $('btn-resend-otp');
  const errBox = $('login-error');
  errBox?.classList.add('hidden');
  btn.disabled = true;
  btn.textContent = 'Sending…';
  try {
    const res = await fetch('/api/auth/resend-otp', { method: 'POST' });
    const data = await res.json();
    if (!res.ok) throw new Error(data.error || 'Unable to resend OTP');
    if ($('login-otp-info')) {
      $('login-otp-info').textContent = `OTP resent to ${data.maskedTarget || 'your registered contact'}.`;
    }
  } catch (err) {
    if (errBox) {
      errBox.textContent = err.message;
      errBox.classList.remove('hidden');
    }
  } finally {
    btn.disabled = false;
    btn.textContent = 'Resend OTP';
  }
});

$('form-login')?.addEventListener('submit', async e => {
  e.preventDefault();
  const errBox = $('login-error');
  const btn = $('btn-do-login');

  errBox.classList.add('hidden');
  btn.disabled = true;
  btn.textContent = loginAwaitingOtp ? 'Verifying…' : 'Logging in…';

  try {
    if (loginAwaitingOtp) {
      const otp = $('login-otp')?.value.trim() || '';
      const res = await fetch('/api/auth/verify-otp', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ otp })
      });
      const data = await res.json();
      if (!res.ok) {
        if (!data.requires_otp) resetLoginModalState();
        throw new Error(data.error || 'OTP verification failed');
      }
      await completeLoginSuccess();
      return;
    }

    const username = $('login-username').value.trim();
    const password = $('login-password').value;
    const res = await fetch('/api/auth/login', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ username, password })
    });
    const data = await res.json();
    if (res.status === 202 || data.requires_otp) {
      enterLoginOtpState(data.message);
      return;
    }
    if (!res.ok) throw new Error(data.error || 'Login failed');
    await completeLoginSuccess();
  } catch (err) {
    errBox.textContent = err.message;
    errBox.classList.remove('hidden');
  } finally {
    btn.disabled = false;
    btn.textContent = loginAwaitingOtp ? 'Verify OTP' : 'Log In';
  }
});

// =========================================================
// 11. MATERIALS SYNC POLLING & SEMESTERS
// =========================================================

const syncButton = $('sync-button');
const syncStatus = $('sync-status');
const syncSemester = $('sync-semester');
let lastSyncRunning = false;
let checkingSyncStatus = false;
let syncPollingTimer = null;

async function updateSemesterOptions(fastOnly = false) {
  const previous = syncSemester.value;
  syncSemester.disabled = true;
  syncSemester.replaceChildren(new Option('Loading semesters…', ''));
  const attSelect = $('attendance-semester-select');
  const gpaSelect = $('gpa-semester-select');

  try {
    const response = await fetch(fastOnly ? '/api/semesters?fast=1' : '/api/semesters', { cache: 'no-store' });
    const result = await response.json();
    if (!response.ok) throw new Error(result.error || 'Semester discovery failed');

    // 1. Sync dropdown
    syncSemester.replaceChildren(new Option('All semesters', ''));
    for (const semester of result.semesters) {
      syncSemester.add(new Option(semester, semester));
    }
    if (previous && [...syncSemester.options].some(option => option.value === previous)) {
      syncSemester.value = previous;
    } else if (result.semesters.length > 0) {
      // Default to student's current/latest active semester
      syncSemester.value = result.semesters[result.semesters.length - 1];
    }
    syncSemester.disabled = lastSyncRunning;

    // 2. Attendance semester dropdown
    if (attSelect) {
      const prevAtt = attSelect.value;
      attSelect.replaceChildren(new Option('All Semesters', ''));
      for (const sem of result.semesters) {
        attSelect.add(new Option(sem, sem));
      }
      if (prevAtt && [...attSelect.options].some(opt => opt.value === prevAtt)) {
        attSelect.value = prevAtt;
      } else if (result.semesters.length > 0) {
        // Automatically default to student's latest active semester (e.g. Sem-3)
        attSelect.value = result.semesters[result.semesters.length - 1];
        loadAttendanceHub(attSelect.value);
      }
    }

    // 3. GPA semester dropdown
    if (gpaSelect) {
      const prevGpa = gpaSelect.value;
      gpaSelect.replaceChildren();
      for (const sem of result.semesters) {
        gpaSelect.add(new Option(sem, sem));
      }
      if (prevGpa && [...gpaSelect.options].some(opt => opt.value === prevGpa)) {
        gpaSelect.value = prevGpa;
      } else if (result.semesters.length > 0) {
        // Automatically default to student's latest active semester (e.g. Sem-3)
        gpaSelect.value = result.semesters[result.semesters.length - 1];
        loadGpaPredictor(gpaSelect.value);
      }
    }
  } catch (error) {
    syncSemester.replaceChildren(new Option('All semesters', ''));
    syncSemester.disabled = false;
  }
  updateSyncButtonLabel();
}

function updateSyncButtonLabel() {
  if (lastSyncRunning) return;
  syncButton.textContent = syncSemester.value ? '↻ Sync Selected Semester' : '↻ Sync Materials';
}

syncSemester.addEventListener('change', updateSyncButtonLabel);
updateSemesterOptions(true);

function startSyncPolling() {
  if (syncPollingTimer === null) syncPollingTimer = setInterval(updateSyncStatus, 2000);
}

function stopSyncPolling() {
  if (syncPollingTimer !== null) clearInterval(syncPollingTimer);
  syncPollingTimer = null;
}

function formatSyncETA(seconds) {
  if (seconds == null || !Number.isFinite(seconds)) return 'Estimating…';
  const value = Math.max(0, Math.round(seconds));
  return value >= 60 ? `~${Math.floor(value / 60)}m ${value % 60}s left` : `~${value}s left`;
}

function renderSyncProgress(state) {
  const panel = $('sync-progress-panel');
  panel.hidden = !state.running && !['complete', 'failed'].includes(state.phase);
  if (panel.hidden) return;

  const percent = typeof state.progress === 'number' ? Math.min(100, Math.max(0, state.progress)) : null;
  $('sync-percent').textContent = percent == null ? '—' : `${Math.round(percent)}%`;
  $('sync-progress-fill').style.width = `${percent || 0}%`;

  const label = state.phase === 'complete' ? 'Sync complete'
    : state.phase === 'failed' ? 'Sync failed'
    : state.phase === 'converting' ? 'Converting PowerPoint slides' : 'Checking and downloading';
  $('sync-progress-label').textContent = label;
  $('sync-current-subject').textContent = state.current_subject || '';

  const total = Number.isInteger(state.total) ? state.total : null;
  $('sync-count').textContent = total === null ? 'Discovering materials…'
    : state.phase === 'converting' ? `${state.processed} / ${total} PPTX files`
    : `${state.processed} / ${total} subjects checked`;

  $('sync-eta').textContent = state.phase === 'complete' ? 'Finished'
    : state.phase === 'failed' ? 'Stopped' : formatSyncETA(state.eta_seconds);

  $('sync-files-count').textContent = `${state.downloaded || 0} new · ${state.skipped || 0} skipped · ${state.converted || 0} converted`
    + (state.failed_files ? ` · ${state.failed_files} failed` : '');
}

async function updateSyncStatus() {
  if (checkingSyncStatus) return;
  checkingSyncStatus = true;
  try {
    const response = await fetch('/api/sync/status', { cache: 'no-store' });
    if (!response.ok) throw new Error('Status unavailable');
    const state = await response.json();
    renderSyncProgress(state);

    syncButton.disabled = Boolean(state.running);
    document.querySelectorAll('.nav-sub-sync').forEach(button => { button.disabled = Boolean(state.running); });
    syncButton.textContent = state.running ? '↻ Syncing…' : (syncSemester.value ? '↻ Sync Selected Semester' : '↻ Sync Materials');
    syncSemester.disabled = Boolean(state.running);

    const names = {
      idle: 'Never synced in this session',
      starting: 'Starting…',
      downloading: 'Downloading materials…',
      converting: 'Converting PPTX to PDF…',
      complete: 'Sync complete',
      failed: 'Sync failed'
    };
    const last = state.last_synced ? ` · Last synced ${new Date(state.last_synced).toLocaleString()}` : '';
    const scope = state.selection ? (state.selection.subject_id ? 'Selected subject · ' : 'Selected semester · ') : '';
    syncStatus.textContent = scope + (state.error || names[state.phase] || 'Ready') + last;

    if (lastSyncRunning && !state.running && state.phase === 'complete') {
      const selectedPath = currentDoc;
      const coursesResponse = await fetch('/api/courses', { cache: 'no-store' });
      if (coursesResponse.ok) {
        courses = await coursesResponse.json();
        indexCourses();
        renderNavigation($('search').value);
        if (activeLibraryTab !== 'library') renderPersonalSide();
        if (selectedPath && catalog.has(selectedPath)) updateBookmarkButton();
      }
    }
    lastSyncRunning = Boolean(state.running);
    if (state.running) startSyncPolling();
    else stopSyncPolling();
  } catch (error) {
    syncStatus.textContent = 'Could not check sync status.';
    if (!lastSyncRunning) stopSyncPolling();
  } finally {
    checkingSyncStatus = false;
  }
}

syncButton.addEventListener('click', async () => {
  syncButton.disabled = true;
  syncStatus.textContent = 'Starting sync…';
  try {
    const response = await fetch('/api/sync', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ semester: syncSemester.value || null })
    });
    const data = await response.json();
    if (response.status === 401) {
      openModal('modal-login');
      throw new Error('Please connect your PESU Academy account to sync materials.');
    }
    if (!response.ok) throw new Error(data.error || 'Could not start sync');
    lastSyncRunning = true;
    startSyncPolling();
    await updateSyncStatus();
  } catch (error) {
    syncStatus.textContent = error.message;
    syncButton.disabled = false;
  }
});

updateSyncStatus();

// =========================================================
// 11B. AI PROVIDER SETTINGS & SLIDES Q&A ASSISTANT
// =========================================================

let aiConfigState = null;
let aiChatHistory = [];

function renderAiSettingsForm(providerOverride = null) {
  if (!aiConfigState) return;
  const meta = aiConfigState.providers_meta || {};
  const provSelect = $('ai-provider-select');
  const modelSelect = $('ai-model-select');
  const customWrap = $('ai-custom-model-wrap');
  const customInput = $('ai-custom-model-input');
  const baseWrap = $('ai-base-url-wrap');
  const baseInput = $('ai-base-url-input');
  const keyInput = $('ai-api-key-input');
  const keyHint = $('ai-key-saved-hint');
  const helpEl = $('ai-provider-help');
  const clearBtn = $('btn-clear-ai-key');
  const badge = $('settings-ai-badge');

  const provider = providerOverride || provSelect?.value || aiConfigState.provider || 'gemini';
  if (provSelect && provSelect.value !== provider) provSelect.value = provider;

  const pMeta = meta[provider] || {};
  const savedModels = aiConfigState.provider_models || {};
  const savedUrls = aiConfigState.provider_base_urls || {};
  const configuredMap = aiConfigState.configured_providers || {};
  const maskedMap = aiConfigState.masked_keys || {};

  const currentModel = savedModels[provider] || pMeta.default_model || '';
  const presetModels = pMeta.models || [];

  if (modelSelect) {
    modelSelect.replaceChildren();
    presetModels.forEach(m => modelSelect.add(new Option(m, m)));
    modelSelect.add(new Option('Custom model…', '__custom__'));
    if (presetModels.includes(currentModel)) {
      modelSelect.value = currentModel;
      customWrap?.classList.add('hidden');
      if (customInput) customInput.value = '';
    } else {
      modelSelect.value = '__custom__';
      customWrap?.classList.remove('hidden');
      if (customInput) customInput.value = currentModel;
    }
  }

  if (baseWrap) {
    baseWrap.classList.toggle('hidden', !pMeta.requires_base_url);
  }
  if (baseInput) {
    baseInput.value = savedUrls[provider] || pMeta.default_base_url || '';
  }

  const hasKey = Boolean(configuredMap[provider]);
  if (keyInput) {
    keyInput.value = '';
    keyInput.placeholder = hasKey
      ? `Saved (${maskedMap[provider]}) — paste new key to replace`
      : (pMeta.key_placeholder || 'Enter API key');
  }
  if (keyHint) {
    keyHint.textContent = hasKey ? `✓ Saved (${maskedMap[provider]})` : '(Not set)';
  }
  if (clearBtn) clearBtn.classList.toggle('hidden', !hasKey);
  if (helpEl) helpEl.textContent = pMeta.help || '';

  if (badge) {
    const activeConfigured = Boolean(aiConfigState.has_api_key) || (aiConfigState.provider === 'custom' && Boolean(aiConfigState.base_url));
    badge.textContent = activeConfigured
      ? `${(meta[aiConfigState.provider]?.label || aiConfigState.provider).split('(')[0].trim()} · ${aiConfigState.model}`
      : 'Not Configured';
    badge.style.color = activeConfigured ? '#34d399' : '';
  }
}

async function loadAiSettings() {
  try {
    const res = await fetch('/api/ai/config', { cache: 'no-store' });
    if (!res.ok) return;
    aiConfigState = await res.json();
    renderAiSettingsForm(aiConfigState.provider);
    updateAiProviderPill();
  } catch (e) {
    console.warn('Could not load AI config:', e);
  }
}

function updateAiProviderPill() {
  const pill = $('ai-provider-pill');
  if (!pill || !aiConfigState) return;
  const meta = aiConfigState.providers_meta || {};
  const label = (meta[aiConfigState.provider]?.label || aiConfigState.provider || 'Gemini').split('(')[0].trim();
  const ready = Boolean(aiConfigState.has_api_key) || (aiConfigState.provider === 'custom' && Boolean(aiConfigState.base_url));
  pill.textContent = ready ? `${label} · ${aiConfigState.model}` : `${label} · API Key Needed`;
  pill.style.color = ready ? '#34d399' : '#fbbf24';
}

function collectAiFormPayload() {
  const provider = $('ai-provider-select')?.value || 'gemini';
  const modelSel = $('ai-model-select')?.value || '';
  const model = modelSel === '__custom__' ? ($('ai-custom-model-input')?.value.trim() || '') : modelSel;
  const apiKey = $('ai-api-key-input')?.value.trim() || '';
  const baseUrl = $('ai-base-url-input')?.value.trim() || '';
  const payload = { provider, model, base_url: baseUrl };
  if (apiKey) payload.api_key = apiKey;
  return payload;
}

$('ai-provider-select')?.addEventListener('change', e => {
  renderAiSettingsForm(e.target.value);
  if ($('ai-settings-status')) $('ai-settings-status').textContent = '';
});

$('ai-model-select')?.addEventListener('change', e => {
  $('ai-custom-model-wrap')?.classList.toggle('hidden', e.target.value !== '__custom__');
});

document.querySelectorAll('.ai-preset-btn').forEach(btn => {
  btn.addEventListener('click', () => {
    if ($('ai-base-url-input')) $('ai-base-url-input').value = btn.dataset.url || '';
    const m = btn.dataset.model || '';
    if ($('ai-model-select') && $('ai-custom-model-input')) {
      const hasOpt = [...$('ai-model-select').options].some(o => o.value === m);
      if (hasOpt) {
        $('ai-model-select').value = m;
        $('ai-custom-model-wrap')?.classList.add('hidden');
      } else {
        $('ai-model-select').value = '__custom__';
        $('ai-custom-model-wrap')?.classList.remove('hidden');
        $('ai-custom-model-input').value = m;
      }
    }
  });
});

$('btn-toggle-ai-key-vis')?.addEventListener('click', () => {
  const inp = $('ai-api-key-input');
  const btn = $('btn-toggle-ai-key-vis');
  if (!inp || !btn) return;
  const isPass = inp.type === 'password';
  inp.type = isPass ? 'text' : 'password';
  btn.textContent = isPass ? 'Hide' : 'Show';
});

$('btn-save-ai-settings')?.addEventListener('click', async () => {
  const statusEl = $('ai-settings-status');
  const payload = collectAiFormPayload();
  try {
    const res = await fetch('/api/ai/config', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    });
    const data = await res.json();
    if (!res.ok) throw new Error(data.error || 'Failed to save AI settings');
    aiConfigState = data.config;
    renderAiSettingsForm(aiConfigState.provider);
    updateAiProviderPill();
    if (statusEl) {
      statusEl.textContent = '✓ AI settings saved locally.';
      statusEl.style.color = '#34d399';
    }
  } catch (err) {
    if (statusEl) {
      statusEl.textContent = '✕ ' + err.message;
      statusEl.style.color = '#f87171';
    }
  }
});

$('btn-test-ai-settings')?.addEventListener('click', async () => {
  const btn = $('btn-test-ai-settings');
  const statusEl = $('ai-settings-status');
  btn.disabled = true;
  btn.textContent = 'Testing…';
  if (statusEl) {
    statusEl.textContent = 'Contacting AI provider…';
    statusEl.style.color = 'var(--text-subtle)';
  }
  try {
    const payload = collectAiFormPayload();
    const res = await fetch('/api/ai/test', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    });
    const data = await res.json();
    if (!res.ok || !data.ok) throw new Error(data.error || 'Connection test failed');
    if (statusEl) {
      statusEl.textContent = '✓ ' + data.message;
      statusEl.style.color = '#34d399';
    }
    showToast(data.message || 'AI connection verified.', 'success');
  } catch (err) {
    if (statusEl) {
      statusEl.textContent = '✕ ' + err.message;
      statusEl.style.color = '#f87171';
    }
  } finally {
    btn.disabled = false;
    btn.textContent = 'Test Connection';
  }
});

$('btn-fetch-ai-models')?.addEventListener('click', async () => {
  const btn = $('btn-fetch-ai-models');
  const modelSel = $('ai-model-select');
  const statusEl = $('ai-settings-status');
  if (!btn || !modelSel) return;
  const payload = collectAiFormPayload();
  const prevValue = modelSel.value;
  btn.disabled = true;
  btn.textContent = 'Loading…';
  try {
    const res = await fetch('/api/ai/models', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload)
    });
    const data = await res.json();
    if (!res.ok || !data.ok) throw new Error(data.error || 'Could not list models');
    const models = data.models || [];
    if (!models.length) throw new Error('Provider returned 0 models.');
    modelSel.replaceChildren();
    models.forEach(m => {
      const opt = document.createElement('option');
      opt.value = m;
      opt.textContent = m;
      modelSel.append(opt);
    });
    const customOpt = document.createElement('option');
    customOpt.value = '__custom__';
    customOpt.textContent = 'Custom model ID...';
    modelSel.append(customOpt);
    if (prevValue && prevValue !== '__custom__' && models.includes(prevValue)) {
      modelSel.value = prevValue;
    } else {
      modelSel.value = models[0];
    }
    $('ai-custom-model-wrap')?.classList.toggle('hidden', modelSel.value !== '__custom__');
    if (statusEl) {
      statusEl.textContent = `✓ Loaded ${models.length} models from ${data.provider || payload.provider}.`;
      statusEl.style.color = '#34d399';
    }
    showToast(`Loaded ${models.length} available models.`, 'success');
  } catch (err) {
    if (statusEl) {
      statusEl.textContent = '✕ ' + err.message;
      statusEl.style.color = '#f87171';
    }
    showToast('Could not fetch models: ' + err.message, 'error');
  } finally {
    btn.disabled = false;
    btn.textContent = 'Refresh';
  }
});

$('btn-clear-ai-key')?.addEventListener('click', async () => {
  const provider = $('ai-provider-select')?.value || 'gemini';
  if (!(await inAppConfirm(`Remove saved API key for ${provider}?`, 'Remove API Key', 'Remove'))) return;
  const res = await fetch('/api/ai/config', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ provider, clear_api_key: true })
  });
  const data = await res.json();
  if (res.ok) {
    aiConfigState = data.config;
    renderAiSettingsForm(provider);
    updateAiProviderPill();
    showToast(`Removed saved API key for ${provider}.`, 'info');
  }
});

function populateAiScopeDropdowns() {
  const scope = $('ai-scope-select')?.value || 'all';
  const semSel = $('ai-sem-select');
  const subjSel = $('ai-subj-select');
  const unitSel = $('ai-unit-select');

  semSel?.classList.toggle('hidden', !['semester', 'subject', 'unit'].includes(scope));
  subjSel?.classList.toggle('hidden', !['subject', 'unit'].includes(scope));
  unitSel?.classList.toggle('hidden', scope !== 'unit');

  if (!semSel || !subjSel || !unitSel) return;

  const sems = Object.keys(courses || {});
  const prevSem = semSel.value;
  semSel.replaceChildren();
  sems.forEach(s => semSel.add(new Option(s, s)));
  if (prevSem && sems.includes(prevSem)) semSel.value = prevSem;

  const activeSem = semSel.value || sems[0] || '';
  const subjEntries = Object.entries((courses || {})[activeSem] || {});
  const prevSubj = subjSel.value;
  subjSel.replaceChildren();
  subjEntries.forEach(([k, v]) => {
    const title = v?.title || k;
    subjSel.add(new Option(title, title));
  });
  if (prevSubj && [...subjSel.options].some(o => o.value === prevSubj)) subjSel.value = prevSubj;

  const activeSubjTitle = subjSel.value;
  const matchedSubj = subjEntries.find(([k, v]) => (v?.title || k) === activeSubjTitle)?.[1];
  const units = Object.keys(matchedSubj?.units || {});
  const prevUnit = unitSel.value;
  unitSel.replaceChildren();
  units.forEach(u => unitSel.add(new Option(u, u)));
  if (prevUnit && units.includes(prevUnit)) unitSel.value = prevUnit;
}

$('ai-scope-select')?.addEventListener('change', populateAiScopeDropdowns);
$('ai-sem-select')?.addEventListener('change', populateAiScopeDropdowns);
$('ai-subj-select')?.addEventListener('change', populateAiScopeDropdowns);

async function refreshAiIndexStats() {
  const el = $('ai-index-stats');
  if (!el) return;
  try {
    const res = await fetch('/api/ai/index-stats', { cache: 'no-store' });
    const data = await res.json();
    el.textContent = `${data.total_pdfs || 0} PDFs · ${data.cached_pages || 0}p indexed`;
  } catch (_) {
    el.textContent = 'Slides ready';
  }
}

async function loadAiWorkspace() {
  populateAiScopeDropdowns();
  await loadAiSettings();
  await refreshAiIndexStats();
}

const openAiSettingsView = () => {
  switchModule('settings');
  $('settings-ai-card')?.scrollIntoView({ behavior: 'smooth' });
};
$('btn-ai-open-settings')?.addEventListener('click', openAiSettingsView);
$('ai-provider-pill')?.addEventListener('click', openAiSettingsView);

let studyAiHistory = [];
let studyAiRichLog = [];
let aiRichLog = [];

$('btn-ask-ai-doc')?.addEventListener('click', () => {
  if (!currentDoc) return;
  const drawer = $('study-ai-drawer');
  if (!drawer) {
    switchModule('ai');
    if ($('ai-scope-select')) {
      $('ai-scope-select').value = 'file';
      populateAiScopeDropdowns();
    }
    $('ai-question-input')?.focus();
    return;
  }
  const willOpen = drawer.classList.contains('hidden');
  drawer.classList.toggle('hidden', !willOpen);
  $('btn-ask-ai-doc')?.classList.toggle('active', willOpen);
  updatePdfPageUI();
  if (willOpen) {
    $('study-ai-input')?.focus();
  }
});

$('btn-study-ai-close')?.addEventListener('click', () => {
  $('study-ai-drawer')?.classList.add('hidden');
  $('btn-ask-ai-doc')?.classList.remove('active');
});

$('btn-study-ai-full')?.addEventListener('click', () => {
  // Carry Slide Copilot conversation into full Ask AI view without losing messages
  if (studyAiRichLog.length > 0) {
    const aiBox = $('ai-chat-messages');
    if (aiBox) {
      aiBox.replaceChildren();
      aiChatHistory = [...studyAiHistory];
      aiRichLog = [...studyAiRichLog];
      studyAiRichLog.forEach(entry => {
        appendAiMessage(entry.role, entry.text, entry.metaText, entry.sources, entry.visuals, entry.actions);
      });
    }
  }
  switchModule('ai');
  if (currentDoc && $('ai-scope-select')) {
    $('ai-scope-select').value = 'file';
    populateAiScopeDropdowns();
  }
  $('ai-question-input')?.focus();
});

$('btn-ai-index-slides')?.addEventListener('click', async () => {
  const btn = $('btn-ai-index-slides');
  btn.disabled = true;
  btn.textContent = 'Indexing…';
  try {
    const res = await fetch('/api/ai/index', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ force: false })
    });
    const data = await res.json();
    if (!res.ok) throw new Error(data.error || 'Indexing failed');
    await refreshAiIndexStats();
    showToast(`Indexed ${data.files_indexed} PDFs (${data.pages_with_text} pages across ${data.subjects_count} subjects).`, 'success');
  } catch (err) {
    showToast('Could not index slides: ' + err.message, 'error');
  } finally {
    btn.disabled = false;
    btn.textContent = 'Reindex';
  }
});

function openImagePreview(url, caption = 'Visual Preview') {
  const img = $('image-preview-img');
  const titleEl = $('image-preview-caption');
  if (img) img.src = url;
  if (titleEl) titleEl.textContent = caption || 'Visual Preview';
  openModal('modal-image-preview');
}

function formatSimpleLatex(expr) {
  let s = escapeHtml(expr);
  const syms = {
    '\\alpha': 'α', '\\beta': 'β', '\\gamma': 'γ', '\\delta': 'δ',
    '\\epsilon': 'ε', '\\theta': 'θ', '\\lambda': 'λ', '\\mu': 'μ',
    '\\pi': 'π', '\\sigma': 'σ', '\\phi': 'φ', '\\omega': 'ω',
    '\\Sigma': 'Σ', '\\Delta': 'Δ', '\\Omega': 'Ω',
    '\\le': '≤', '\\leq': '≤', '\\ge': '≥', '\\geq': '≥',
    '\\neq': '≠', '\\approx': '≈', '\\times': '×', '\\cdot': '·',
    '\\pm': '±', '\\to': '→', '\\rightarrow': '→', '\\infty': '∞'
  };
  Object.entries(syms).forEach(([k, v]) => {
    s = s.split(k).join(v);
  });
  s = s.replace(/\_\{([^}]+)\}/g, '<sub>$1</sub>').replace(/\_([A-Za-z0-9])/g, '<sub>$1</sub>');
  s = s.replace(/\^\{([^}]+)\}/g, '<sup>$1</sup>').replace(/\^([A-Za-z0-9])/g, '<sup>$1</sup>');
  return `<span class="ai-math">${s}</span>`;
}

function resolveCitedFile(hintText, sources = []) {
  const hint = String(hintText || '').trim().toLowerCase();
  if (hint && Array.isArray(sources)) {
    const matched = sources.find(s =>
      (s.title || '').toLowerCase().includes(hint) ||
      (s.file_path || '').toLowerCase().includes(hint)
    );
    if (matched?.file_path) return matched;
  }
  if (currentDoc) {
    return {
      file_path: currentDoc,
      title: $('document-title')?.textContent || currentDoc.split(/[\\/]/).pop() || currentDoc,
      breadcrumb: $('document-path')?.textContent || ''
    };
  }
  if (Array.isArray(sources) && sources.length) {
    return sources[0];
  }
  return null;
}

function linkifySlideCitations(htmlEscapedText, sources = []) {
  const makeLink = (label, fileHint, pageNum) => {
    const pg = Math.max(1, parseInt(pageNum || '1', 10) || 1);
    const resolved = resolveCitedFile(fileHint, sources);
    const fp = resolved?.file_path ? escapeHtml(resolved.file_path) : '';
    const ttl = resolved?.title ? escapeHtml(resolved.title) : '';
    const crumb = resolved?.breadcrumb ? escapeHtml(resolved.breadcrumb) : '';
    if (!fp) return label;
    return `<button type="button" class="ai-page-link" data-file="${fp}" data-title="${ttl}" data-crumb="${crumb}" data-page="${pg}" title="Jump to Page ${pg}">${label}</button>`;
  };

  // [Filename | Page 16] or [Filename | p. 16]
  let out = htmlEscapedText.replace(
    /\[([^\[\]|]+?)\s*\|\s*(?:Pages?|p\.?)\s*(\d+(?:\s*,\s*\d+)*)\]/gi,
    (_, fname, pagesStr) => {
      const firstPg = pagesStr.split(',')[0].trim();
      return makeLink(`[${fname.trim()} | Page ${pagesStr.trim()}]`, fname.trim(), firstPg);
    }
  );
  // [Page 5] or [Page 5, 6]
  out = out.replace(
    /\[(?:Pages?|p\.?)\s*(\d+(?:\s*,\s*\d+)*)\]/gi,
    (_, pagesStr) => {
      const firstPg = pagesStr.split(',')[0].trim();
      return makeLink(`[Page ${pagesStr.trim()}]`, '', firstPg);
    }
  );
  // Unbracketed `Page 16` not inside a tag attribute
  out = out.replace(
    /(^|[\s(])(Page\s+(\d{1,4}))(?![^<]*<\/button>)/gi,
    (full, lead, lbl, pg) => `${lead}${makeLink(lbl, '', pg)}`
  );
  return out;
}

function renderAiMarkdown(rawText, sources = []) {
  const text = String(rawText || '').replace(/\r\n/g, '\n');
  const blocks = text.split(/```/);
  let html = '';

  const formatInline = line => {
    const mathHolders = [];
    const withMathTokens = String(line).replace(/\$([^$\n]{1,120})\$/g, (_, expr) => {
      const idx = mathHolders.length;
      mathHolders.push(formatSimpleLatex(expr));
      return `@@MATH${idx}@@`;
    });
    let s = escapeHtml(withMathTokens);
    s = s.replace(/`([^`]+)`/g, '<code>$1</code>');
    s = s.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
    s = s.replace(/\*([^*]+)\*/g, '<em>$1</em>');
    s = linkifySlideCitations(s, sources);
    s = s.replace(/@@MATH(\d+)@@/g, (_, idx) => mathHolders[Number(idx)] || '');
    return s;
  };

  blocks.forEach((seg, idx) => {
    if (idx % 2 === 1) {
      const nl = seg.indexOf('\n');
      const codeBody = nl >= 0 ? seg.slice(nl + 1) : seg;
      html += `<pre><code>${escapeHtml(codeBody)}</code></pre>`;
      return;
    }

    const lines = seg.split('\n');
    let inList = false;
    lines.forEach(rawLine => {
      const trimmed = rawLine.trim();
      if (!trimmed) {
        if (inList) {
          html += '</ul>';
          inList = false;
        }
        return;
      }
      if (/^#{1,4}\s+/.test(trimmed)) {
        if (inList) {
          html += '</ul>';
          inList = false;
        }
        html += `<h4>${formatInline(trimmed.replace(/^#{1,4}\s+/, ''))}</h4>`;
      } else if (/^[-*•]\s+/.test(trimmed) || /^\d+\.\s+/.test(trimmed)) {
        if (!inList) {
          html += '<ul>';
          inList = true;
        }
        html += `<li>${formatInline(trimmed.replace(/^([-*•]|\d+\.)\s+/, ''))}</li>`;
      } else {
        if (inList) {
          html += '</ul>';
          inList = false;
        }
        html += `<p>${formatInline(trimmed)}</p>`;
      }
    });
    if (inList) html += '</ul>';
  });

  return html || `<p>${escapeHtml(text)}</p>`;
}

function jumpToSlideCitation(filePath, title, breadcrumb, pageNum, openCopilotSide = true) {
  const pg = Math.max(1, parseInt(pageNum || 1, 10) || 1);
  if (currentDoc && currentDoc === filePath) {
    if (activeModule !== 'study') switchModule('study');
    scrollToPdfPage(pg, true);
  } else if (filePath) {
    openFile({ path: filePath, name: title || filePath }, title || filePath, breadcrumb || '', null, pg);
  }
  if (openCopilotSide) {
    // Keep Slide Copilot open beside the jumped slide
    if ($('view-ai')?.classList.contains('active') === false || activeModule === 'study') {
      const drawer = $('study-ai-drawer');
      if (drawer && drawer.classList.contains('hidden')) {
        drawer.classList.remove('hidden');
        $('btn-ask-ai-doc')?.classList.add('active');
      }
      updatePdfPageUI();
    }
  }
}

function renderAiMessageInto(box, role, text, metaText = '', sources = [], visuals = [], actions = []) {
  if (!box) return null;
  box.querySelector('.ai-welcome-box')?.remove();
  box.querySelector('.study-ai-welcome')?.remove();

  const msg = document.createElement('div');
  msg.className = `ai-msg ${role === 'user' ? 'ai-msg-user' : 'ai-msg-assistant'}`;

  if (metaText) {
    const metaEl = document.createElement('div');
    metaEl.className = 'ai-msg-meta';
    metaEl.textContent = metaText;
    msg.appendChild(metaEl);
  }

  const bodyEl = document.createElement('div');
  bodyEl.className = 'ai-msg-body';
  if (role === 'assistant') {
    bodyEl.innerHTML = renderAiMarkdown(text, sources);
    bodyEl.addEventListener('click', evt => {
      const linkBtn = evt.target.closest('.ai-page-link');
      if (!linkBtn) return;
      const fromMainAi = box.id === 'ai-chat-messages';
      if (fromMainAi && aiRichLog.length > 0) {
        // Carry active Ask AI chat into side Slide Copilot when clicking an inline slide hyperlink
        const studyBox = $('study-ai-messages');
        if (studyBox) {
          studyBox.replaceChildren();
          studyAiHistory = [...aiChatHistory];
          studyAiRichLog = [...aiRichLog];
          aiRichLog.forEach(entry => {
            appendStudyAiMessage(entry.role, entry.text, entry.metaText, entry.sources, entry.visuals, entry.actions);
          });
        }
      }
      jumpToSlideCitation(
        linkBtn.dataset.file || currentDoc,
        linkBtn.dataset.title || '',
        linkBtn.dataset.crumb || '',
        parseInt(linkBtn.dataset.page || '1', 10),
        true
      );
    });
  } else {
    bodyEl.textContent = text;
  }
  msg.appendChild(bodyEl);

  if (actions && actions.length) {
    const actWrap = document.createElement('div');
    actWrap.className = 'ai-action-list';
    actions.forEach(act => {
      if (act?.type === 'add_assignment' && act.assignment) {
        const a = act.assignment;
        const pill = document.createElement('span');
        pill.className = 'ai-action-chip';
        pill.textContent = `✓ Added: ${a.title} (${a.subject} · Due ${a.due_date})`;
        actWrap.appendChild(pill);
      }
    });
    if (actWrap.children.length) msg.appendChild(actWrap);
  }

  if (visuals && visuals.length) {
    const visGrid = document.createElement('div');
    visGrid.className = 'ai-visuals-grid';
    visuals.forEach(vis => {
      if (!vis?.url) return;
      const card = document.createElement('div');
      card.className = 'ai-visual-card';
      card.addEventListener('click', () => openImagePreview(vis.url, vis.caption || vis.source_label || 'Visual'));

      const img = document.createElement('img');
      img.className = 'ai-visual-img';
      img.src = vis.url;
      img.alt = vis.caption || 'Visual explanation';
      img.loading = 'lazy';
      img.addEventListener('error', () => card.remove());

      const meta = document.createElement('div');
      meta.className = 'ai-visual-meta';
      const tag = document.createElement('span');
      tag.className = 'ai-visual-tag';
      tag.textContent = vis.source_label || 'Lecture Slide';
      const cap = document.createElement('div');
      cap.className = 'ai-visual-caption';
      cap.textContent = vis.caption || '';
      meta.append(tag, cap);
      card.append(img, meta);
      visGrid.appendChild(card);
    });
    if (visGrid.children.length) msg.appendChild(visGrid);
  }

  box.appendChild(msg);
  box.scrollTop = box.scrollHeight;
  return msg;
}

function appendAiMessage(role, text, metaText = '', sources = [], visuals = [], actions = []) {
  return renderAiMessageInto($('ai-chat-messages'), role, text, metaText, sources, visuals, actions);
}

function appendStudyAiMessage(role, text, metaText = '', sources = [], visuals = [], actions = []) {
  return renderAiMessageInto($('study-ai-messages'), role, text, metaText, sources, visuals, actions);
}

function handleAiResponseActions(actions) {
  if (actions && actions.some(a => a?.type === 'add_assignment')) {
    if (typeof loadAssignmentsList === 'function') loadAssignmentsList();
    showToast('Assignment added to Assignments tracker.', 'success');
  }
}

async function sendAiQuestion(questionText) {
  const q = (questionText || '').trim();
  if (!q) return;

  const scope = $('ai-scope-select')?.value || 'all';
  const semester = $('ai-sem-select')?.value || '';
  const subject = $('ai-subj-select')?.value || '';
  const unit = $('ai-unit-select')?.value || '';
  const filePath = scope === 'file' ? (currentDoc || '') : '';

  if (scope === 'file' && !filePath) {
    showToast('Open a PDF slide in Study Space first, or choose "All Slides".', 'info');
    return;
  }

  appendAiMessage('user', q);
  aiRichLog.push({ role: 'user', text: q, metaText: '', sources: [], visuals: [], actions: [] });
  const sendBtn = $('btn-ai-send');
  if (sendBtn) {
    sendBtn.disabled = true;
    sendBtn.textContent = '…';
  }
  const pendingMsg = appendAiMessage('assistant', 'Searching slides and preparing answer…', 'Thinking');

  try {
    const res = await fetch('/api/ai/ask', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        question: q,
        scope,
        semester,
        subject,
        unit,
        file_path: filePath,
        current_page: scope === 'file' && filePath ? currentPdfPage : null,
        history: aiChatHistory.slice(-8)
      })
    });
    const data = await res.json();
    pendingMsg?.remove();
    if (!res.ok) {
      throw new Error(data.error || 'AI request failed');
    }
    aiChatHistory.push({ role: 'user', content: q });
    aiChatHistory.push({ role: 'assistant', content: data.answer });
    aiRichLog.push({
      role: 'assistant',
      text: data.answer,
      metaText: `${data.model} · searched ${data.slides_searched} PDF(s)`,
      sources: data.sources || [],
      visuals: data.visuals || [],
      actions: data.actions || []
    });
    appendAiMessage(
      'assistant',
      data.answer,
      `${data.model} · searched ${data.slides_searched} PDF(s)`,
      data.sources || [],
      data.visuals || [],
      data.actions || []
    );
    handleAiResponseActions(data.actions || []);
    refreshAiIndexStats();
  } catch (err) {
    pendingMsg?.remove();
    appendAiMessage('assistant', `Error: ${err.message}\n\nCheck your AI Provider & API Key in Settings.`, 'Error');
  } finally {
    if (sendBtn) {
      sendBtn.disabled = false;
      sendBtn.textContent = '↑';
    }
  }
}

async function sendStudyAiQuestion(questionText) {
  const q = (questionText || '').trim();
  if (!q) return;
  if (!currentDoc) {
    showToast('Open a PDF lecture slide first.', 'info');
    return;
  }

  const drawerMode = $('study-ai-scope')?.value || 'page';
  const docParts = String(currentDoc).split('/');
  const scope = drawerMode === 'subject' ? 'subject' : 'file';
  const semester = docParts.length >= 2 ? docParts[0] : '';
  const subject = docParts.length >= 3 ? docParts[1] : '';

  appendStudyAiMessage('user', q);
  studyAiRichLog.push({ role: 'user', text: q, metaText: '', sources: [], visuals: [], actions: [] });
  const sendBtn = $('btn-study-ai-send');
  if (sendBtn) {
    sendBtn.disabled = true;
    sendBtn.textContent = '…';
  }
  const pendingMsg = appendStudyAiMessage(
    'assistant',
    `Inspecting slide page ${currentPdfPage}…`,
    'Thinking'
  );

  try {
    const res = await fetch('/api/ai/ask', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        question: q,
        scope,
        semester,
        subject,
        file_path: currentDoc,
        current_page: currentPdfPage,
        history: studyAiHistory.slice(-8)
      })
    });
    const data = await res.json();
    pendingMsg?.remove();
    if (!res.ok) {
      throw new Error(data.error || 'AI request failed');
    }
    studyAiHistory.push({ role: 'user', content: q });
    studyAiHistory.push({ role: 'assistant', content: data.answer });
    studyAiRichLog.push({
      role: 'assistant',
      text: data.answer,
      metaText: `${data.model} · Page ${currentPdfPage}`,
      sources: data.sources || [],
      visuals: data.visuals || [],
      actions: data.actions || []
    });
    appendStudyAiMessage(
      'assistant',
      data.answer,
      `${data.model} · Page ${currentPdfPage}`,
      data.sources || [],
      data.visuals || [],
      data.actions || []
    );
    handleAiResponseActions(data.actions || []);
  } catch (err) {
    pendingMsg?.remove();
    appendStudyAiMessage('assistant', `Error: ${err.message}\n\nCheck your AI Provider & API Key in Settings.`, 'Error');
  } finally {
    if (sendBtn) {
      sendBtn.disabled = false;
      sendBtn.textContent = '↑';
    }
  }
}

$('study-ai-form')?.addEventListener('submit', e => {
  e.preventDefault();
  const inp = $('study-ai-input');
  const q = inp?.value || '';
  if (inp) {
    inp.value = '';
    inp.style.height = 'auto';
  }
  sendStudyAiQuestion(q);
});

const studyAiInput = $('study-ai-input');
if (studyAiInput) {
  studyAiInput.addEventListener('input', () => {
    studyAiInput.style.height = 'auto';
    studyAiInput.style.height = `${Math.min(120, studyAiInput.scrollHeight)}px`;
  });
  studyAiInput.addEventListener('keydown', e => {
    if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault();
      $('study-ai-form')?.requestSubmit();
    }
  });
}

$('study-ai-messages')?.addEventListener('click', e => {
  const chip = e.target.closest('.study-ai-chip');
  if (chip) {
    sendStudyAiQuestion(chip.dataset.prompt || chip.textContent);
  }
});

const STUDY_AI_WELCOME_HTML = `
  <div class="study-ai-welcome">
    <p>Ask directly about the slide you're viewing, or tell me to add an assignment.</p>
    <div class="study-ai-quick-chips">
      <button type="button" class="study-ai-chip" data-prompt="What's this thing I'm looking at? Explain this slide clearly.">What's on this slide?</button>
      <button type="button" class="study-ai-chip" data-prompt="Summarize the key formulas and takeaways from this page.">Key takeaways</button>
      <button type="button" class="study-ai-chip" data-prompt="Create 3 exam-style questions based on this slide.">Quiz me</button>
    </div>
  </div>
`;

$('btn-study-ai-clear')?.addEventListener('click', () => {
  studyAiHistory = [];
  studyAiRichLog = [];
  const box = $('study-ai-messages');
  if (box) box.innerHTML = STUDY_AI_WELCOME_HTML;
});

function attachVoiceButton(btnEl, inputEl, onSubmitText) {
  if (!btnEl || !inputEl) return;
  let mode = null; // 'speech' | 'media' | 'pywebview'
  let recognition = null;
  let mediaRecorder = null;
  let mediaStream = null;
  let chunks = [];
  let baseText = '';

  const resetUi = () => {
    mode = null;
    btnEl.classList.remove('recording');
    btnEl.title = 'Speak question';
  };

  const transcribeBlobOrBase64 = async (b64, mimeType) => {
    btnEl.disabled = true;
    try {
      const res = await fetch('/api/ai/transcribe', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ audio_b64: b64, mime_type: mimeType })
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error || 'Transcription failed');
      const spoken = (data.text || '').trim();
      if (spoken) {
        const finalMsg = (baseText ? `${baseText} ${spoken}` : spoken).trim();
        inputEl.value = '';
        inputEl.style.height = 'auto';
        onSubmitText(finalMsg);
      } else {
        showToast('Could not hear speech. Please try again.', 'info');
      }
    } catch (err) {
      showToast(err.message || 'Voice transcription failed.', 'error');
    } finally {
      btnEl.disabled = false;
    }
  };

  const stopRecording = async () => {
    const activeMode = mode;
    resetUi();
    if (activeMode === 'speech' && recognition) {
      try { recognition.stop(); } catch (_) {}
      recognition = null;
      return;
    }
    if (activeMode === 'media' && mediaRecorder) {
      try {
        if (mediaRecorder.state !== 'inactive') mediaRecorder.stop();
      } catch (_) {}
      return;
    }
    if (activeMode === 'pywebview' && window.pywebview?.api?.stop_voice_capture) {
      btnEl.disabled = true;
      try {
        const res = await window.pywebview.api.stop_voice_capture();
        if (res?.ok && res.audio_b64) {
          await transcribeBlobOrBase64(res.audio_b64, res.mime_type || 'audio/mp4');
        } else if (res?.error) {
          showToast(res.error, 'error');
        }
      } catch (err) {
        showToast('Could not stop voice recording.', 'error');
      } finally {
        btnEl.disabled = false;
      }
    }
  };

  btnEl.addEventListener('click', async () => {
    if (mode) {
      await stopRecording();
      return;
    }

    baseText = (inputEl.value || '').trim();

    // Layer 1: Native Browser SpeechRecognition / webkitSpeechRecognition
    const SpeechRec = window.SpeechRecognition || window.webkitSpeechRecognition;
    if (SpeechRec) {
      try {
        recognition = new SpeechRec();
        recognition.lang = 'en-US';
        recognition.interimResults = true;
        recognition.continuous = false;
        let finalTranscript = '';

        recognition.onresult = evt => {
          let interim = '';
          for (let i = evt.resultIndex; i < evt.results.length; i++) {
            const tr = evt.results[i][0]?.transcript || '';
            if (evt.results[i].isFinal) {
              finalTranscript += tr + ' ';
            } else {
              interim += tr;
            }
          }
          const combined = [baseText, (finalTranscript + interim).trim()].filter(Boolean).join(' ');
          inputEl.value = combined;
          inputEl.style.height = 'auto';
          inputEl.style.height = `${Math.min(140, inputEl.scrollHeight)}px`;
        };

        recognition.onerror = async evt => {
          const errCode = evt?.error || '';
          resetUi();
          recognition = null;
          if (errCode === 'not-allowed' || errCode === 'service-not-allowed' || errCode === 'audio-capture') {
            // Fall through to MediaRecorder / PyWebView fallback below
            await startMediaOrDesktopFallback();
          } else if (errCode && errCode !== 'no-speech' && errCode !== 'aborted') {
            showToast(`Speech recognition error: ${errCode}`, 'error');
          }
        };

        recognition.onend = () => {
          const wasSpeech = mode === 'speech';
          resetUi();
          recognition = null;
          const spoken = (finalTranscript || '').trim();
          const finalMsg = (inputEl.value || '').trim();
          if (wasSpeech && finalMsg && spoken) {
            inputEl.value = '';
            inputEl.style.height = 'auto';
            onSubmitText(finalMsg);
          }
        };

        mode = 'speech';
        btnEl.classList.add('recording');
        btnEl.title = 'Listening… click to stop & send';
        recognition.start();
        return;
      } catch (_) {
        resetUi();
        recognition = null;
      }
    }

    await startMediaOrDesktopFallback();
  });

  async function startMediaOrDesktopFallback() {
    // Layer 2: MediaRecorder + /api/ai/transcribe
    if (navigator.mediaDevices?.getUserMedia && typeof MediaRecorder !== 'undefined') {
      try {
        mediaStream = await navigator.mediaDevices.getUserMedia({ audio: true });
        const mime = MediaRecorder.isTypeSupported('audio/webm;codecs=opus')
          ? 'audio/webm;codecs=opus'
          : (MediaRecorder.isTypeSupported('audio/mp4') ? 'audio/mp4' : 'audio/webm');
        chunks = [];
        mediaRecorder = new MediaRecorder(mediaStream, { mimeType: mime });
        mediaRecorder.ondataavailable = e => {
          if (e.data && e.data.size > 0) chunks.push(e.data);
        };
        mediaRecorder.onstop = () => {
          mediaStream?.getTracks().forEach(t => t.stop());
          mediaStream = null;
          const blob = new Blob(chunks, { type: mime });
          chunks = [];
          const reader = new FileReader();
          reader.onloadend = () => {
            if (typeof reader.result === 'string') {
              transcribeBlobOrBase64(reader.result, mime);
            }
          };
          reader.readAsDataURL(blob);
        };
        mode = 'media';
        btnEl.classList.add('recording');
        btnEl.title = 'Recording… click to stop & send';
        mediaRecorder.start();
        return;
      } catch (_) {
        if (mediaStream) {
          mediaStream.getTracks().forEach(t => t.stop());
          mediaStream = null;
        }
        resetUi();
      }
    }

    // Layer 3: macOS PyWebView native bridge fallback
    if (window.pywebview?.api?.start_voice_capture) {
      const started = await window.pywebview.api.start_voice_capture();
      if (started?.ok) {
        mode = 'pywebview';
        btnEl.classList.add('recording');
        btnEl.title = 'Recording via macOS mic… click to stop & send';
        return;
      }
      showToast(started?.error || 'Could not start microphone.', 'error');
      return;
    }

    showToast('Microphone/speech input is unavailable in this browser.', 'error');
  }
}

attachVoiceButton($('btn-ai-mic'), $('ai-question-input'), q => sendAiQuestion(q));
attachVoiceButton($('btn-study-ai-mic'), $('study-ai-input'), q => sendStudyAiQuestion(q));

$('ai-ask-form')?.addEventListener('submit', e => {
  e.preventDefault();
  const inp = $('ai-question-input');
  const q = inp?.value || '';
  if (inp) {
    inp.value = '';
    inp.style.height = 'auto';
  }
  sendAiQuestion(q);
});

const aiQuestionInput = $('ai-question-input');
if (aiQuestionInput) {
  aiQuestionInput.addEventListener('input', () => {
    aiQuestionInput.style.height = 'auto';
    aiQuestionInput.style.height = `${Math.min(150, aiQuestionInput.scrollHeight)}px`;
  });
  aiQuestionInput.addEventListener('keydown', e => {
    if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault();
      $('ai-ask-form')?.requestSubmit();
    }
  });
}

$('ai-chat-messages')?.addEventListener('click', e => {
  const chip = e.target.closest('.ai-prompt-chip');
  if (chip) {
    sendAiQuestion(chip.dataset.prompt || chip.textContent);
  }
});

const AI_WELCOME_HTML = `
  <div class="ai-welcome-box">
    <h1 class="ai-welcome-title">What do you want to study?</h1>
    <p class="subtle">Ask across your slides, inspect slide snapshots and ASCII diagrams, add assignments, or practice with Quiz &amp; Flashcards.</p>
    <div class="ai-quick-prompts">
      <button class="ai-prompt-chip" type="button" data-prompt="What subjects and topics are covered across all my available slides?">
        <strong>Overview slides</strong>
        <span>Subjects &amp; units indexed</span>
      </button>
      <button class="ai-prompt-chip" type="button" data-prompt="Summarize the key concepts and definitions from these slides.">
        <strong>Summarize key concepts</strong>
        <span>Definitions &amp; core takeaways</span>
      </button>
      <button class="ai-prompt-chip" type="button" data-prompt="Explain a core concept from the slides with a clear ASCII diagram and slide snapshot.">
        <strong>Visual explanation</strong>
        <span>Slide figures &amp; ASCII diagrams</span>
      </button>
      <button class="ai-prompt-chip" type="button" data-prompt="Create 5 exam-style practice questions with answers based on these slides.">
        <strong>Practice questions</strong>
        <span>Exam prep with solutions</span>
      </button>
    </div>
  </div>
`;

$('btn-ai-clear-chat')?.addEventListener('click', () => {
  aiChatHistory = [];
  aiRichLog = [];
  const box = $('ai-chat-messages');
  if (box) box.innerHTML = AI_WELCOME_HTML;
});

// --- Wi-Fi Two-Way Sync Settings Card ---
let lastWifiSyncUrl = '';

async function refreshWifiSyncInfo() {
  const urlEl = $('wifi-sync-url-text');
  const sumEl = $('wifi-sync-summary');
  try {
    const res = await fetch('/api/mobile/sync-info', { cache: 'no-store' });
    if (!res.ok) return;
    const data = await res.json();
    lastWifiSyncUrl = data.primary_url || '';
    if (urlEl) urlEl.textContent = lastWifiSyncUrl || 'Unavailable';
    const c = data.counts || {};
    if (sumEl) {
      sumEl.textContent = `Ready to merge: ${c.slides ?? 0} PDFs · ${c.assignments ?? 0} assignments · ${c.page_notes ?? 0} pinned notes · ${c.bookmarks ?? 0} bookmarks · ${c.isa_marks ?? 0} grade cards`;
    }
  } catch (_) {}
}

$('btn-refresh-wifi-info')?.addEventListener('click', refreshWifiSyncInfo);
$('btn-copy-wifi-url')?.addEventListener('click', async () => {
  if (!lastWifiSyncUrl) return;
  try {
    await navigator.clipboard.writeText(lastWifiSyncUrl);
    showToast(`Copied ${lastWifiSyncUrl}`, 'success');
  } catch (_) {
    showToast(lastWifiSyncUrl, 'info');
  }
});

// --- Interactive Flashcards & Practice Quiz ---
let studySetState = {
  items: [],
  idx: 0,
  flipped: false,
  mode: 'flashcards',
  score: 0,
  answered: 0,
  sessionMissed: [],
  savedMissed: [],
  timerId: null,
  timerSec: 0,
  fromCopilot: false
};

async function refreshMissedTopicsBar() {
  try {
    const res = await fetch('/api/study-missed-topics', { cache: 'no-store' });
    if (!res.ok) return;
    const data = await res.json();
    studySetState.savedMissed = data.topics || [];
    const bar = $('study-set-missed-bar');
    const drillBtn = $('btn-drill-missed-topics');
    if (bar) {
      if (studySetState.savedMissed.length) {
        bar.textContent = `Missed topics to review: ${studySetState.savedMissed.slice(0, 6).join(', ')}`;
        bar.classList.remove('hidden');
        drillBtn?.classList.remove('hidden');
      } else {
        bar.classList.add('hidden');
        drillBtn?.classList.add('hidden');
      }
    }
  } catch (_) {}
}

function stopStudySetTimer() {
  if (studySetState.timerId) {
    clearInterval(studySetState.timerId);
    studySetState.timerId = null;
  }
}

function syncStudySetControls() {
  const isQuiz = $('study-set-mode')?.value === 'quiz';
  $('study-set-qtype')?.classList.toggle('hidden', !isQuiz);
  $('study-set-timer-wrap')?.classList.toggle('hidden', !isQuiz);
}

$('study-set-mode')?.addEventListener('change', syncStudySetControls);

function openStudySetModal(fromCopilot = false) {
  stopStudySetTimer();
  studySetState.fromCopilot = Boolean(fromCopilot);
  studySetState.items = [];
  $('study-set-stage')?.classList.add('hidden');
  syncStudySetControls();
  refreshMissedTopicsBar();
  openModal('modal-study-set');
}

$('btn-ai-quiz')?.addEventListener('click', () => openStudySetModal(false));
$('btn-study-ai-quiz')?.addEventListener('click', () => openStudySetModal(true));

async function generateAndStartStudySet(focusTopics = []) {
  stopStudySetTimer();
  const mode = $('study-set-mode')?.value || 'flashcards';
  const questionType = $('study-set-qtype')?.value || 'mixed';
  const count = parseInt($('study-set-count')?.value || '8', 10);
  const stage = $('study-set-stage');
  const genBtn = $('btn-generate-study-set');

  let scope = $('ai-scope-select')?.value || 'all';
  let semester = $('ai-sem-select')?.value || '';
  let subject = $('ai-subj-select')?.value || '';
  let unit = $('ai-unit-select')?.value || '';
  let filePath = scope === 'file' ? (currentDoc || '') : '';
  let curPg = null;

  if (studySetState.fromCopilot && currentDoc) {
    const drawerMode = $('study-ai-scope')?.value || 'page';
    const docParts = String(currentDoc).split('/');
    scope = drawerMode === 'subject' ? 'subject' : 'file';
    semester = docParts.length >= 2 ? docParts[0] : '';
    subject = docParts.length >= 3 ? docParts[1] : '';
    filePath = currentDoc;
    curPg = currentPdfPage;
  }

  if (genBtn) {
    genBtn.disabled = true;
    genBtn.textContent = 'Generating…';
  }
  if (stage) {
    stage.classList.remove('hidden');
    stage.innerHTML = `<p class="subtle">Generating ${count} ${mode} items from slides…</p>`;
  }

  try {
    const res = await fetch('/api/ai/study-set', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        mode,
        question_type: questionType,
        scope,
        semester,
        subject,
        unit,
        file_path: filePath,
        current_page: curPg,
        count,
        focus_topics: focusTopics
      })
    });
    const data = await res.json();
    if (!res.ok) throw new Error(data.error || 'Could not generate study set');
    studySetState.mode = data.mode || mode;
    studySetState.items = data.items || [];
    studySetState.idx = 0;
    studySetState.flipped = false;
    studySetState.score = 0;
    studySetState.answered = 0;
    studySetState.sessionMissed = [];
    renderStudySetCard();
  } catch (err) {
    if (stage) stage.innerHTML = `<p class="error-text">${escapeHtml(err.message)}</p>`;
  } finally {
    if (genBtn) {
      genBtn.disabled = false;
      genBtn.textContent = '✦ Generate Now';
    }
  }
}

$('btn-generate-study-set')?.addEventListener('click', () => generateAndStartStudySet([]));
$('btn-drill-missed-topics')?.addEventListener('click', () => generateAndStartStudySet(studySetState.savedMissed));

async function recordTopicResult(topic, wasCorrect) {
  if (!topic) return;
  if (!wasCorrect && !studySetState.sessionMissed.includes(topic)) {
    studySetState.sessionMissed.push(topic);
  }
  try {
    await fetch('/api/study-missed-topics', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(wasCorrect ? { remove: [topic] } : { add: [topic] })
    });
    refreshMissedTopicsBar();
  } catch (_) {}
}

function renderStudySetCard() {
  stopStudySetTimer();
  const stage = $('study-set-stage');
  if (!stage) return;
  const items = studySetState.items || [];
  if (!items.length) {
    stage.innerHTML = '<p class="subtle">No items generated yet.</p>';
    return;
  }
  if (studySetState.idx >= items.length) {
    const missedText = studySetState.sessionMissed.length
      ? `<p class="subtle" style="margin-top:6px;">Missed topics saved for review: <strong>${escapeHtml(studySetState.sessionMissed.join(', '))}</strong></p>`
      : '<p class="subtle" style="margin-top:6px;">All topics cleared cleanly.</p>';
    stage.innerHTML = `
      <div class="study-flashcard" style="cursor:default;">
        <div class="study-flashcard-side">COMPLETE</div>
        <div class="study-flashcard-text">Score: ${studySetState.score} / ${items.length}</div>
        ${missedText}
      </div>
    `;
    return;
  }

  const item = items[studySetState.idx];
  const progress = `Item ${studySetState.idx + 1} / ${items.length} · ${escapeHtml(item.topic || '')}`;
  const isTimed = studySetState.mode === 'quiz' && $('study-set-timed')?.checked;

  if (studySetState.mode === 'flashcards') {
    const showingBack = studySetState.flipped;
    stage.innerHTML = `
      <div class="study-card-nav-row" style="margin-top:0; margin-bottom:8px;">
        <span class="subtle">${progress}</span>
        <span class="badge-chip">Page ${item.page || 1}</span>
      </div>
      <div id="active-flashcard" class="study-flashcard">
        <div class="study-flashcard-side">${showingBack ? 'ANSWER (click to flip)' : 'PROMPT (click to flip)'}</div>
        <div class="study-flashcard-text">${escapeHtml(showingBack ? item.answer : item.front)}</div>
        ${showingBack && item.explanation ? `<div class="subtle">${escapeHtml(item.explanation)}</div>` : ''}
      </div>
      <div class="study-card-nav-row">
        <button id="btn-fc-missed" class="action-danger" type="button">✕ Missed it</button>
        <button id="btn-fc-flip" class="action" type="button">↻ Flip Card</button>
        <button id="btn-fc-gotit" class="action" type="button" style="border-color: var(--color-safe-border); color: var(--color-safe-text);">✓ Got it</button>
      </div>
    `;
    $('active-flashcard')?.addEventListener('click', () => {
      studySetState.flipped = !studySetState.flipped;
      renderStudySetCard();
    });
    $('btn-fc-flip')?.addEventListener('click', () => {
      studySetState.flipped = !studySetState.flipped;
      renderStudySetCard();
    });
    $('btn-fc-gotit')?.addEventListener('click', () => {
      studySetState.score++;
      recordTopicResult(item.topic, true);
      studySetState.idx++;
      studySetState.flipped = false;
      renderStudySetCard();
    });
    $('btn-fc-missed')?.addEventListener('click', () => {
      recordTopicResult(item.topic, false);
      studySetState.idx++;
      studySetState.flipped = false;
      renderStudySetCard();
    });
    return;
  }

  // Quiz mode (MCQ or 2-mark/4-mark)
  const isMcq = item.type === 'mcq' && Array.isArray(item.options) && item.options.length > 0;
  let timerHtml = isTimed ? `<span id="study-quiz-timer" class="badge-chip">45s</span>` : '';
  let bodyHtml = '';
  if (isMcq) {
    bodyHtml = `<div class="study-quiz-options">${item.options.map((o, oi) =>
      `<button type="button" class="study-quiz-opt" data-opt="${oi}">${String.fromCharCode(65 + oi)}. ${escapeHtml(o)}</button>`
    ).join('')}</div><div id="study-quiz-feedback" class="subtle" style="margin-top:8px;"></div>`;
  } else {
    bodyHtml = `
      <div style="margin-top:10px;">
        <button id="btn-quiz-reveal" class="action" type="button">Show Model Answer</button>
        <div id="study-quiz-model-ans" class="hidden" style="margin-top:10px; padding:10px 12px; border-radius:8px; background:var(--bg-surface); border:1px solid var(--border-subtle);">
          <div style="font-size:13px; color:var(--text-main); line-height:1.5;">${escapeHtml(item.answer)}</div>
          ${item.explanation ? `<div class="subtle" style="margin-top:6px;">${escapeHtml(item.explanation)}</div>` : ''}
          <div class="study-card-nav-row" style="margin-top:10px;">
            <button id="btn-q-missed" class="action-danger" type="button">✕ Need Review</button>
            <button id="btn-q-gotit" class="action" type="button" style="border-color: var(--color-safe-border); color: var(--color-safe-text);">✓ Got It</button>
          </div>
        </div>
      </div>`;
  }

  stage.innerHTML = `
    <div class="study-card-nav-row" style="margin-top:0; margin-bottom:8px;">
      <span class="subtle">${progress} · ${escapeHtml(item.type)} (${item.marks || 1}m)</span>
      <div style="display:flex; gap:6px; align-items:center;">${timerHtml}<span class="badge-chip">Page ${item.page || 1}</span></div>
    </div>
    <div style="font-size:14.5px; font-weight:600; color:var(--text-main); line-height:1.45;">${escapeHtml(item.question || item.front)}</div>
    ${bodyHtml}
    <div class="study-card-nav-row">
      <span class="subtle">Score: ${studySetState.score} / ${items.length}</span>
      <button id="btn-quiz-next" class="action hidden" type="button">Next →</button>
    </div>
  `;

  if (isTimed) {
    studySetState.timerSec = 45;
    studySetState.timerId = setInterval(() => {
      studySetState.timerSec--;
      const tEl = $('study-quiz-timer');
      if (tEl) tEl.textContent = `${Math.max(0, studySetState.timerSec)}s`;
      if (studySetState.timerSec <= 0) {
        stopStudySetTimer();
        recordTopicResult(item.topic, false);
        $('btn-quiz-next')?.classList.remove('hidden');
      }
    }, 1000);
  }

  if (isMcq) {
    let locked = false;
    stage.querySelectorAll('.study-quiz-opt').forEach(btn => {
      btn.addEventListener('click', () => {
        if (locked) return;
        locked = true;
        stopStudySetTimer();
        const chosen = parseInt(btn.dataset.opt, 10);
        const correct = Number(item.correct_index ?? 0);
        stage.querySelectorAll('.study-quiz-opt').forEach((b, bi) => {
          if (bi === correct) b.classList.add('correct');
          else if (bi === chosen && chosen !== correct) b.classList.add('wrong');
        });
        const ok = chosen === correct;
        if (ok) studySetState.score++;
        recordTopicResult(item.topic, ok);
        const fb = $('study-quiz-feedback');
        if (fb) fb.textContent = item.explanation || (ok ? 'Correct!' : `Answer: ${item.answer}`);
        $('btn-quiz-next')?.classList.remove('hidden');
      });
    });
  } else {
    $('btn-quiz-reveal')?.addEventListener('click', () => {
      stopStudySetTimer();
      $('study-quiz-model-ans')?.classList.remove('hidden');
    });
    $('btn-q-gotit')?.addEventListener('click', () => {
      studySetState.score++;
      recordTopicResult(item.topic, true);
      studySetState.idx++;
      renderStudySetCard();
    });
    $('btn-q-missed')?.addEventListener('click', () => {
      recordTopicResult(item.topic, false);
      studySetState.idx++;
      renderStudySetCard();
    });
  }

  $('btn-quiz-next')?.addEventListener('click', () => {
    studySetState.idx++;
    renderStudySetCard();
  });
}

// =========================================================
// 12. INITIALIZATION
// =========================================================

async function loadCourses() {
  try {
    const res = await fetch('/api/courses', { cache: 'no-store' });
    if (res.ok) {
      courses = await res.json();
      indexCourses();
      renderNavigation($('search')?.value || '');
      populateAiScopeDropdowns();
    }
  } catch (err) {
    console.error('Failed to load courses:', err);
  }
}

async function initApplication() {
  try {
    if (localStorage.getItem('betterpesu-sidebar-collapsed') === '1') {
      setSidebarCollapsed(true);
    }
  } catch (_) {}

  await loadCourses();

  // Load saved bookmarks, page notes & recent documents from backend DB
  await Promise.all([loadBookmarksAndRecent(), loadPageNotes()]);

  // Restore previous session state (last viewed doc, page number, active tab)
  await restoreSavedState();

  checkSystemAndAuth();
  loadAiSettings();
  refreshWifiSyncInfo();
}

initApplication();

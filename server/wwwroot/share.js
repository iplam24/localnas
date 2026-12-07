(() => {
  const $ = (id) => document.getElementById(id);

  const match = window.location.pathname.match(/\/s\/([^/]+)/);
  const token = match ? decodeURIComponent(match[1]) : "";

  const state = {
    share: null,
    currentFolderId: null,
    items: [],
    lbIndex: -1,
    theme: localStorage.getItem("upanh_share_theme") || "dark",
  };

  function applyTheme(t) {
    state.theme = t === "light" ? "light" : "dark";
    document.documentElement.setAttribute("data-theme", state.theme);
    localStorage.setItem("upanh_share_theme", state.theme);
  }

  function formatBytes(bytes) {
    if (!bytes || bytes <= 0) return "0 B";
    const units = ["B", "KB", "MB", "GB", "TB"];
    const idx = Math.min(units.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)));
    return (bytes / Math.pow(1024, idx)).toFixed(idx >= 2 ? 2 : 0) + " " + units[idx];
  }

  function formatDateTime(iso) {
    const d = new Date(iso);
    return Number.isNaN(d.getTime()) ? (iso || "") : d.toLocaleString("vi-VN");
  }

  function escapeHtml(str) {
    return String(str || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function thumbUrl(mediaId) {
    return `/api/public/shares/${encodeURIComponent(token)}/media/${mediaId}/thumb`;
  }

  function fileUrl(mediaId, download = false) {
    const base = `/api/public/shares/${encodeURIComponent(token)}/media/${mediaId}/file`;
    return download ? `${base}?download=1` : base;
  }

  function zipUrl(folderId = null) {
    const base = `/api/public/shares/${encodeURIComponent(token)}/zip`;
    return folderId ? `${base}?folderId=${folderId}` : base;
  }

  function showError(msg) {
    $("share-lock-screen").classList.add("hidden");
    $("share-main").classList.add("hidden");
    $("share-error-msg").textContent = msg;
    $("share-error-screen").classList.remove("hidden");
  }

  async function loadShare(folderId = null) {
    if (!token) {
      showError("Đường dẫn chia sẻ không hợp lệ.");
      return;
    }

    state.currentFolderId = folderId;
    const qs = folderId ? `?folderId=${folderId}` : "";
    const res = await fetch(`/api/public/shares/${encodeURIComponent(token)}${qs}`, { credentials: "same-origin" });
    const data = await res.json().catch(() => ({}));

    if (!res.ok) {
      showError(data.error || "Liên kết chia sẻ không tồn tại hoặc đã hết hạn.");
      return;
    }

    if (data.status === "locked") {
      $("share-error-screen").classList.add("hidden");
      $("share-main").classList.add("hidden");
      $("lock-title").textContent = data.title || "Nội dung được bảo vệ";
      if (data.description) {
        $("lock-desc").textContent = data.description;
        $("lock-desc").classList.remove("hidden");
      }
      $("share-lock-screen").classList.remove("hidden");
      return;
    }

    state.share = data.share;
    state.items = data.items || [];
    $("share-error-screen").classList.add("hidden");
    $("share-lock-screen").classList.add("hidden");
    $("share-main").classList.remove("hidden");

    document.title = `${data.share.title} — UpAnh Share`;
    $("share-title").textContent = data.share.title;

    const metaParts = [
      data.share.targetType === "folder" ? "Thư mục chia sẻ" : data.share.targetType === "collection" ? "Bộ sưu tập" : "Tệp chia sẻ",
      `${data.share.viewCount} lượt xem`,
    ];
    if (data.share.expiresAt) metaParts.push(`Hết hạn: ${formatDateTime(data.share.expiresAt)}`);
    $("share-meta").textContent = metaParts.join(" • ");

    if (data.share.description) {
      $("share-desc").textContent = data.share.description;
      $("share-desc").classList.remove("hidden");
    } else {
      $("share-desc").classList.add("hidden");
    }

    const canDl = !!data.share.allowDownload;
    if (data.share.targetType === "media" && state.items.length === 1) {
      $("collection-view").classList.add("hidden");
      $("download-all-btn").classList.add("hidden");
      renderSingleShowcase(state.items[0], canDl);
    } else {
      $("single-showcase").classList.add("hidden");
      $("collection-view").classList.remove("hidden");
      const folders = data.folders || [];
      const hasDownloadables = canDl && (state.items.length > 0 || folders.length > 0);
      $("download-all-btn").classList.toggle("hidden", !hasDownloadables);
      if (hasDownloadables) {
        $("download-all-btn").href = zipUrl(data.currentFolderId || null);
      }
      renderCollectionOrFolder(data, canDl);
    }
  }

  function renderStageContent(container, item, canDownload) {
    container.innerHTML = "";
    const url = fileUrl(item.id, false);
    if (item.mediaType === "video") {
      const video = document.createElement("video");
      video.src = url;
      video.controls = true;
      video.playsInline = true;
      if (!canDownload) video.controlsList = "nodownload";
      container.appendChild(video);
    } else if (item.mediaType === "file") {
      if (item.mimeType === "application/pdf") {
        const frame = document.createElement("iframe");
        frame.src = url;
        frame.className = "lb-pdf";
        container.appendChild(frame);
      } else if ((item.mimeType || "").startsWith("audio/")) {
        const box = document.createElement("div");
        box.className = "lb-file-card";
        box.innerHTML = `<span class="file-ext-pill">AUDIO</span><strong>${escapeHtml(item.fileName)}</strong>`;
        const audio = document.createElement("audio");
        audio.src = url;
        audio.controls = true;
        audio.style.width = "100%";
        box.appendChild(audio);
        container.appendChild(box);
      } else {
        const ext = (item.fileName.includes(".") ? item.fileName.split(".").pop() : "FILE").toUpperCase();
        const box = document.createElement("div");
        box.className = "lb-file-card";
        box.innerHTML = `
          <span class="file-ext-pill">${escapeHtml(ext)}</span>
          <strong>${escapeHtml(item.fileName)}</strong>
          <span class="muted">${formatBytes(item.fileSize)} • ${escapeHtml(item.mimeType)}</span>
          ${canDownload ? `<a class="btn btn-primary" href="${fileUrl(item.id, true)}" download>Tải tệp về máy</a>` : '<span class="muted">Chế độ chỉ xem</span>'}
        `;
        container.appendChild(box);
      }
    } else {
      const img = document.createElement("img");
      img.src = url;
      img.alt = item.fileName;
      container.appendChild(img);
    }
  }

  function renderSingleShowcase(item, canDownload) {
    $("single-showcase").classList.remove("hidden");
    renderStageContent($("single-stage"), item, canDownload);
    $("single-filename").textContent = item.fileName;
    $("single-fileinfo").textContent = `${formatDateTime(item.takenAt)} • ${formatBytes(item.fileSize)}`;
    const dlBtn = $("single-download-btn");
    dlBtn.classList.toggle("hidden", !canDownload);
    if (canDownload) dlBtn.href = fileUrl(item.id, true);
  }

  function renderCollectionOrFolder(data) {
    const bc = $("share-breadcrumbs");
    const crumbs = data.breadcrumbs || [];
    bc.innerHTML = "";
    bc.classList.toggle("hidden", crumbs.length <= 1);
    crumbs.forEach((b, idx) => {
      if (idx > 0) {
        const sep = document.createElement("span");
        sep.className = "muted";
        sep.textContent = "/";
        bc.appendChild(sep);
      }
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `crumb-btn${idx === crumbs.length - 1 ? " current" : ""}`;
      btn.textContent = b.name;
      btn.addEventListener("click", () => loadShare(b.id));
      bc.appendChild(btn);
    });

    const folders = data.folders || [];
    const fGrid = $("share-folders-grid");
    fGrid.innerHTML = "";
    $("share-folders-wrap").classList.toggle("hidden", folders.length === 0);
    folders.forEach((f) => {
      const card = document.createElement("div");
      card.className = "folder-card";
      card.addEventListener("click", () => loadShare(f.id));

      const cover = document.createElement("div");
      const previews = f.previewMediaIds || [];
      cover.className = `folder-cover${previews.length === 1 ? " single" : ""}`;
      if (previews.length > 0) {
        previews.slice(0, 4).forEach((mid) => {
          const img = document.createElement("img");
          img.loading = "lazy";
          img.src = thumbUrl(mid);
          img.alt = f.name;
          cover.appendChild(img);
        });
      } else {
        const empty = document.createElement("div");
        empty.className = "folder-cover-empty";
        empty.innerHTML = `<svg viewBox="0 0 24 24" fill="${escapeHtml(f.color)}"><path d="M10 4H4c-1.1 0-2 .9-2 2v12c0 1.1.9 2 2 2h16c1.1 0 2-.9 2-2V8c0-1.1-.9-2-2-2h-8l-2-2z"/></svg>`;
        cover.appendChild(empty);
      }
      card.appendChild(cover);

      const accent = document.createElement("div");
      accent.className = "folder-accent";
      accent.style.background = f.color || "#4f46e5";
      card.appendChild(accent);

      const body = document.createElement("div");
      body.className = "folder-body";
      body.innerHTML = `
        <div class="folder-name">${escapeHtml(f.name)}</div>
        <div class="folder-meta">${f.itemCount} mục${f.subfolderCount > 0 ? ` • ${f.subfolderCount} thư mục con` : ""}</div>
      `;
      card.appendChild(body);
      fGrid.appendChild(card);
    });

    const iGrid = $("share-items-grid");
    iGrid.innerHTML = "";
    $("share-items-wrap").classList.toggle("hidden", state.items.length === 0);
    state.items.forEach((item, idx) => {
      const card = document.createElement("div");
      card.className = "media-card";
      card.addEventListener("click", () => openLightbox(idx));

      if (item.mediaType === "file") {
        const ext = (item.fileName.includes(".") ? item.fileName.split(".").pop() : "FILE").toUpperCase();
        const tile = document.createElement("div");
        tile.className = "file-tile";
        tile.innerHTML = `
          <span class="file-ext-pill">${escapeHtml(ext.slice(0, 6))}</span>
          <span class="file-tile-name">${escapeHtml(item.fileName)}</span>
          <span class="muted" style="font-size:11px">${formatBytes(item.fileSize)}</span>
        `;
        card.appendChild(tile);
      } else if (item.thumbPath) {
        const img = document.createElement("img");
        img.loading = "lazy";
        img.src = thumbUrl(item.id);
        img.alt = item.fileName;
        card.appendChild(img);
      } else {
        const tile = document.createElement("div");
        tile.className = "file-tile";
        tile.innerHTML = `<span class="file-tile-name">${escapeHtml(item.fileName)}</span>`;
        card.appendChild(tile);
      }

      if (item.mediaType === "video") {
        const badge = document.createElement("span");
        badge.className = "video-badge";
        badge.textContent = "▶ Video";
        card.appendChild(badge);
      }
      iGrid.appendChild(card);
    });

    $("share-empty").classList.toggle("hidden", folders.length > 0 || state.items.length > 0);
  }

  function openLightbox(index) {
    if (index < 0 || index >= state.items.length) return;
    state.lbIndex = index;
    const item = state.items[index];
    const canDl = !!state.share?.allowDownload;
    renderStageContent($("lb-stage"), item, canDl);
    $("lb-filename").textContent = item.fileName;
    $("lb-info").textContent = `${formatDateTime(item.takenAt)} • ${formatBytes(item.fileSize)}`;
    const dl = $("lb-download");
    dl.classList.toggle("hidden", !canDl);
    if (canDl) dl.href = fileUrl(item.id, true);
    $("lightbox").classList.remove("hidden");
  }

  function closeLightbox() {
    $("lb-stage").innerHTML = "";
    $("lightbox").classList.add("hidden");
    state.lbIndex = -1;
  }

  $("theme-btn").addEventListener("click", () => {
    applyTheme(state.theme === "dark" ? "light" : "dark");
  });

  $("unlock-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    $("unlock-error").classList.add("hidden");
    const password = $("unlock-password").value;
    const res = await fetch(`/api/public/shares/${encodeURIComponent(token)}/unlock`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      credentials: "same-origin",
      body: JSON.stringify({ password }),
    });
    if (!res.ok) {
      const err = await res.json().catch(() => ({}));
      $("unlock-error").textContent = err.error || "Mật khẩu không đúng.";
      $("unlock-error").classList.remove("hidden");
      return;
    }
    $("unlock-password").value = "";
    await loadShare(null);
  });

  $("lb-close").addEventListener("click", closeLightbox);
  $("lb-prev").addEventListener("click", () => {
    if (state.lbIndex > 0) openLightbox(state.lbIndex - 1);
  });
  $("lb-next").addEventListener("click", () => {
    if (state.lbIndex + 1 < state.items.length) openLightbox(state.lbIndex + 1);
  });
  document.addEventListener("keydown", (e) => {
    if ($("lightbox").classList.contains("hidden")) return;
    if (e.key === "Escape") closeLightbox();
    if (e.key === "ArrowLeft" && state.lbIndex > 0) openLightbox(state.lbIndex - 1);
    if (e.key === "ArrowRight" && state.lbIndex + 1 < state.items.length) openLightbox(state.lbIndex + 1);
  });

  applyTheme(state.theme);
  loadShare(null);
})();

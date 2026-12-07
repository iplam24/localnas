(() => {
  const $ = (id) => document.getElementById(id);

  const state = {
    items: [],
    nextCursor: null,
    loading: false,
    mode: "all",
    album: "",
    search: "",
    lbIndex: -1,
    lastQrToken: "",
    selectedVaultPaths: [],
    availableDrives: [],
    activeWriteVault: "",
  };

  function formatBytes(bytes) {
    if (!bytes || bytes <= 0) return "0 B";
    const units = ["B", "KB", "MB", "GB", "TB"];
    const idx = Math.min(units.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)));
    return (bytes / Math.pow(1024, idx)).toFixed(idx >= 2 ? 2 : 0) + " " + units[idx];
  }

  function formatDayLabel(iso) {
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return "Không rõ ngày";
    return d.toLocaleDateString("vi-VN", {
      weekday: "short",
      day: "2-digit",
      month: "2-digit",
      year: "numeric",
    });
  }

  function formatDateTime(iso) {
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return iso || "";
    return d.toLocaleString("vi-VN");
  }

  async function apiFetch(url, options = {}) {
    const res = await fetch(url, { credentials: "same-origin", ...options });
    if (res.status === 401) {
      showLogin();
      throw new Error("Phiên đăng nhập hết hạn.");
    }
    return res;
  }

  function showLogin(storageOffline = false) {
    $("app-shell").classList.add("hidden");
    $("login-screen").classList.remove("hidden");
    $("login-offline-alert").classList.toggle("hidden", !storageOffline);
    $("login-password").focus();
  }

  function showApp() {
    $("login-screen").classList.add("hidden");
    $("app-shell").classList.remove("hidden");
  }

  function switchTab(tab) {
    document.querySelectorAll(".nav-tab").forEach((b) => {
      b.classList.toggle("active", b.dataset.tab === tab);
    });
    $("tab-gallery").classList.toggle("hidden", tab !== "gallery");
    $("tab-admin").classList.toggle("hidden", tab !== "admin");
    if (tab === "admin") {
      loadDrives();
      loadStats();
      loadTokens();
      loadNetworkInfo();
    }
  }

  async function init() {
    bindEvents();
    try {
      const res = await fetch("/api/auth/me", { credentials: "same-origin" });
      const data = await res.json();
      if (!data.authenticated) {
        showLogin(!data.storageOnline);
        return;
      }
      showApp();
      $("qr-server-url").value = window.location.origin;
      if (!data.storageOnline) {
        switchTab("admin");
        return;
      }
      await Promise.all([loadAlbums(), loadGallery(true), loadStats(), loadNetworkInfo(), loadDrives()]);
    } catch {
      showLogin(false);
    }
  }

  function bindEvents() {
    $("login-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      $("login-error").classList.add("hidden");
      const password = $("login-password").value;
      const res = await fetch("/api/auth/login", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        credentials: "same-origin",
        body: JSON.stringify({ password }),
      });
      if (!res.ok) {
        const err = await res.json().catch(() => ({}));
        $("login-error").textContent = err.error || "Đăng nhập thất bại.";
        $("login-error").classList.remove("hidden");
        return;
      }
      $("login-password").value = "";
      const meRes = await fetch("/api/auth/me", { credentials: "same-origin" });
      const me = await meRes.json().catch(() => ({}));
      showApp();
      $("qr-server-url").value = window.location.origin;
      if (!me.storageOnline) {
        switchTab("admin");
        return;
      }
      await Promise.all([loadAlbums(), loadGallery(true), loadStats(), loadNetworkInfo(), loadDrives()]);
    });

    $("logout-btn").addEventListener("click", async () => {
      await fetch("/api/auth/logout", { method: "POST", credentials: "same-origin" });
      showLogin(false);
    });

    document.querySelectorAll(".nav-tab").forEach((btn) => {
      btn.addEventListener("click", () => switchTab(btn.dataset.tab));
    });

    document.querySelectorAll(".filter-pill").forEach((pill) => {
      pill.addEventListener("click", () => {
        document.querySelectorAll(".filter-pill").forEach((p) => p.classList.remove("active"));
        pill.classList.add("active");
        state.mode = pill.dataset.mode || "all";
        $("empty-trash-btn").classList.toggle("hidden", state.mode !== "trash");
        loadGallery(true);
      });
    });

    $("empty-trash-btn").addEventListener("click", async () => {
      if (!confirm("Xóa vĩnh viễn toàn bộ ảnh/video trong Thùng rác khỏi ổ cứng?")) return;
      const res = await apiFetch("/api/media/trash/empty", { method: "POST" });
      if (res.ok) {
        await Promise.all([loadGallery(true), loadStats(), loadAlbums()]);
      }
    });

    $("album-filter").addEventListener("change", (e) => {
      state.album = e.target.value;
      loadGallery(true);
    });

    let searchTimer = null;
    $("search-input").addEventListener("input", (e) => {
      clearTimeout(searchTimer);
      searchTimer = setTimeout(() => {
        state.search = e.target.value.trim();
        loadGallery(true);
      }, 300);
    });

    $("refresh-gallery-btn").addEventListener("click", () => {
      loadAlbums();
      loadGallery(true);
    });

    $("load-more-btn").addEventListener("click", () => loadGallery(false));

    $("web-upload-input").addEventListener("change", async (e) => {
      const files = Array.from(e.target.files || []);
      e.target.value = "";
      if (files.length > 0) {
        await uploadFilesFromBrowser(files);
      }
    });

    // Global drag & drop upload for any file
    let dragCounter = 0;
    window.addEventListener("dragenter", (e) => {
      if ($("app-shell").classList.contains("hidden")) return;
      e.preventDefault();
      dragCounter++;
      $("drop-overlay").classList.remove("hidden");
    });
    window.addEventListener("dragover", (e) => {
      if ($("app-shell").classList.contains("hidden")) return;
      e.preventDefault();
    });
    window.addEventListener("dragleave", () => {
      dragCounter = Math.max(0, dragCounter - 1);
      if (dragCounter === 0) {
        $("drop-overlay").classList.add("hidden");
      }
    });
    window.addEventListener("drop", async (e) => {
      if ($("app-shell").classList.contains("hidden")) return;
      e.preventDefault();
      dragCounter = 0;
      $("drop-overlay").classList.add("hidden");
      const files = Array.from(e.dataTransfer?.files || []);
      if (files.length > 0) {
        await uploadFilesFromBrowser(files);
      }
    });

    // Admin actions
    $("refresh-drives-btn").addEventListener("click", loadDrives);

    $("add-custom-vault-btn").addEventListener("click", () => {
      state.selectedVaultPaths.push("D:\\UpAnhVault");
      renderDrivePool();
    });

    $("vault-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const msg = $("vault-msg");
      const btn = $("vault-save-btn");
      const vaultPaths = state.selectedVaultPaths.map((p) => p.trim()).filter(Boolean);
      const minFreeSpaceGb = Math.max(0, parseInt($("min-free-gb-input").value || "2", 10) || 0);
      const copyAuth = $("vault-copy-auth").checked;
      if (vaultPaths.length === 0) {
        msg.textContent = "Hãy chọn ít nhất 1 ổ cứng hoặc thư mục lưu trữ.";
        msg.style.color = "#f87171";
        return;
      }

      msg.textContent = "Đang kiểm tra quyền ghi và cấu hình các ổ lưu trữ...";
      msg.style.color = "var(--muted)";
      btn.disabled = true;

      try {
        const res = await apiFetch("/api/admin/vault-pool", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ vaultPaths, minFreeSpaceGb, copyAuth }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok) {
          msg.textContent = data.error || "Không áp dụng được danh sách ổ đĩa này.";
          msg.style.color = "#f87171";
          return;
        }
        const activeTarget = data.activeWriteVault || (data.vaultPaths || [])[0] || "";
        msg.textContent = `Đã lưu ${(data.vaultPaths || []).length} ổ! Đang ghi file mới vào: ${activeTarget}`;
        msg.style.color = "#6ee7b7";
        await Promise.all([loadDrives(), loadStats(), loadTokens(), loadAlbums(), loadGallery(true)]);
      } catch (err) {
        msg.textContent = `Lỗi: ${err.message}`;
        msg.style.color = "#f87171";
      } finally {
        btn.disabled = false;
      }
    });

    $("refresh-stats-btn").addEventListener("click", () => {
      loadStats();
      loadTokens();
      loadNetworkInfo();
    });

    $("rebuild-thumbs-btn").addEventListener("click", async () => {
      const res = await apiFetch("/api/admin/rebuild-thumbs", { method: "POST" });
      const data = await res.json();
      $("admin-action-msg").textContent = `Đã đưa ${data.queued || 0} ảnh vào hàng đợi tạo thumbnail.`;
    });

    $("qr-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const serverUrl = $("qr-server-url").value.trim();
      const deviceName = $("qr-device-name").value.trim() || "Android";
      const res = await apiFetch("/api/admin/pairing-qr", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ serverUrl, deviceName }),
      });
      const data = await res.json();
      if (!res.ok) {
        alert(data.error || "Không tạo được mã QR");
        return;
      }
      state.lastQrToken = data.token;
      $("qr-image").src = data.qrDataUri;
      $("qr-out-url").textContent = data.serverUrl;
      $("qr-out-token").textContent = data.token;
      $("qr-result").classList.remove("hidden");
      loadTokens();
    });

    $("copy-token-btn").addEventListener("click", async () => {
      if (!state.lastQrToken) return;
      await navigator.clipboard.writeText(state.lastQrToken);
      $("copy-token-btn").textContent = "Đã sao chép!";
      setTimeout(() => { $("copy-token-btn").textContent = "Sao chép Token"; }, 1500);
    });

    $("password-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const msg = $("pass-msg");
      msg.textContent = "";
      const currentPassword = $("cur-pass").value;
      const newPassword = $("new-pass").value;
      const res = await apiFetch("/api/admin/password", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ currentPassword, newPassword }),
      });
      const data = await res.json();
      if (!res.ok) {
        msg.textContent = data.error || "Đổi mật khẩu thất bại.";
        msg.style.color = "#f87171";
        return;
      }
      $("cur-pass").value = "";
      $("new-pass").value = "";
      msg.textContent = "Đã cập nhật mật khẩu thành công.";
      msg.style.color = "#6ee7b7";
    });

    // Lightbox
    $("lb-close").addEventListener("click", closeLightbox);
    $("lb-prev").addEventListener("click", () => navigateLightbox(-1));
    $("lb-next").addEventListener("click", () => navigateLightbox(1));
    $("lb-fav").addEventListener("click", toggleCurrentFavorite);
    $("lb-restore").addEventListener("click", restoreCurrentLightboxItem);
    $("lb-delete").addEventListener("click", deleteCurrentLightboxItem);
    document.addEventListener("keydown", (e) => {
      if ($("lightbox").classList.contains("hidden")) return;
      if (e.key === "Escape") closeLightbox();
      if (e.key === "ArrowLeft") navigateLightbox(-1);
      if (e.key === "ArrowRight") navigateLightbox(1);
    });
  }

  async function loadAlbums() {
    try {
      const res = await apiFetch("/api/media/albums");
      const data = await res.json();
      const sel = $("album-filter");
      const prev = sel.value;
      sel.innerHTML = '<option value="">Tất cả album</option>';
      for (const a of data.albums || []) {
        const opt = document.createElement("option");
        opt.value = a.name === "Khác" ? "" : a.name;
        opt.textContent = `${a.name} (${a.count})`;
        sel.appendChild(opt);
      }
      sel.value = prev;
    } catch {
      // ignore
    }
  }

  async function loadGallery(reset) {
    if (state.loading) return;
    state.loading = true;
    try {
      if (reset) {
        state.items = [];
        state.nextCursor = null;
        $("gallery-timeline").innerHTML = "";
      }

      const params = new URLSearchParams({ limit: "60" });
      if (state.nextCursor) params.set("cursor", state.nextCursor);
      if (state.mode === "image" || state.mode === "video" || state.mode === "file") {
        params.set("type", state.mode);
      }
      if (state.mode === "favorite") params.set("favorite", "1");
      if (state.mode === "trash") params.set("trash", "1");
      if (state.album) params.set("album", state.album);
      if (state.search) params.set("search", state.search);

      const res = await apiFetch(`/api/media?${params.toString()}`);
      const data = await res.json();
      const newItems = data.items || [];
      const startIndex = state.items.length;
      state.items.push(...newItems);
      state.nextCursor = data.nextCursor || null;

      $("gallery-empty").classList.toggle("hidden", state.items.length > 0);
      $("load-more-wrap").classList.toggle("hidden", !state.nextCursor);

      renderItems(newItems, startIndex);
    } finally {
      state.loading = false;
    }
  }

  function renderItems(newItems, startIndex) {
    const timeline = $("gallery-timeline");
    let currentDay = timeline.lastElementChild?.dataset?.day || null;
    let currentGrid = timeline.lastElementChild?.querySelector(".media-grid") || null;

    newItems.forEach((item, offset) => {
      const idx = startIndex + offset;
      const dayKey = (item.takenAt || "").slice(0, 10);
      if (dayKey !== currentDay || !currentGrid) {
        currentDay = dayKey;
        const section = document.createElement("section");
        section.className = "day-group";
        section.dataset.day = dayKey;
        const h = document.createElement("h3");
        h.className = "day-header";
        h.textContent = formatDayLabel(item.takenAt);
        currentGrid = document.createElement("div");
        currentGrid.className = "media-grid";
        section.appendChild(h);
        section.appendChild(currentGrid);
        timeline.appendChild(section);
      }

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
          <span class="file-tile-size">${formatBytes(item.fileSize)}</span>
        `;
        card.appendChild(tile);
      } else if (item.thumbPath) {
        const img = document.createElement("img");
        img.loading = "lazy";
        img.src = `/api/media/${item.id}/thumb`;
        img.alt = item.fileName;
        img.onerror = () => {
          img.remove();
          const fb = document.createElement("div");
          fb.className = "media-fallback";
          fb.textContent = item.fileName;
          card.appendChild(fb);
        };
        card.appendChild(img);
      } else {
        const fb = document.createElement("div");
        fb.className = "media-fallback";
        fb.textContent = item.mediaType === "video" ? `🎬 ${item.fileName}` : item.fileName;
        card.appendChild(fb);
      }

      if (item.mediaType === "video") {
        const badge = document.createElement("span");
        badge.className = "video-badge";
        badge.textContent = "▶ Video";
        card.appendChild(badge);
      }

      if (item.isFavorite) {
        const fav = document.createElement("span");
        fav.className = "fav-badge";
        fav.textContent = "❤️";
        card.appendChild(fav);
      }

      currentGrid.appendChild(card);
    });
  }

  function openLightbox(index) {
    if (index < 0 || index >= state.items.length) return;
    state.lbIndex = index;
    const item = state.items[index];
    const stage = $("lb-stage");
    stage.innerHTML = "";

    const fileUrl = `/api/media/${item.id}/file`;
    if (item.mediaType === "video") {
      const video = document.createElement("video");
      video.src = fileUrl;
      video.controls = true;
      video.autoplay = true;
      video.playsInline = true;
      stage.appendChild(video);
    } else if (item.mediaType === "file") {
      if (item.mimeType === "application/pdf") {
        const frame = document.createElement("iframe");
        frame.src = fileUrl;
        frame.className = "lb-pdf";
        stage.appendChild(frame);
      } else if ((item.mimeType || "").startsWith("audio/")) {
        const box = document.createElement("div");
        box.className = "lb-file-card";
        box.innerHTML = `<span class="file-ext-pill">AUDIO</span><strong>${escapeHtml(item.fileName)}</strong>`;
        const audio = document.createElement("audio");
        audio.src = fileUrl;
        audio.controls = true;
        audio.autoplay = true;
        audio.style.width = "100%";
        box.appendChild(audio);
        stage.appendChild(box);
      } else {
        const ext = (item.fileName.includes(".") ? item.fileName.split(".").pop() : "FILE").toUpperCase();
        const box = document.createElement("div");
        box.className = "lb-file-card";
        box.innerHTML = `
          <span class="file-ext-pill">${escapeHtml(ext)}</span>
          <strong>${escapeHtml(item.fileName)}</strong>
          <span class="muted">${formatBytes(item.fileSize)} • ${escapeHtml(item.mimeType)}</span>
          <a class="btn btn-primary" href="${fileUrl}?download=1" download>Tải file về máy</a>
        `;
        stage.appendChild(box);
      }
    } else {
      const img = document.createElement("img");
      img.src = fileUrl;
      img.alt = item.fileName;
      stage.appendChild(img);
    }

    $("lb-filename").textContent = item.fileName;
    const parts = [formatDateTime(item.takenAt), formatBytes(item.fileSize)];
    if (item.albumName) parts.push(item.albumName);
    if (item.deviceName) parts.push(item.deviceName);
    $("lb-info").textContent = parts.join(" • ");
    $("lb-download").href = `${fileUrl}?download=1`;
    const isTrash = state.mode === "trash";
    $("lb-fav").classList.toggle("hidden", isTrash);
    $("lb-fav").textContent = item.isFavorite ? "❤️ Đã thích" : "🤍 Yêu thích";
    $("lb-restore").classList.toggle("hidden", !isTrash);
    $("lb-delete").textContent = isTrash ? "Xóa vĩnh viễn" : "Chuyển thùng rác";
    $("lightbox").classList.remove("hidden");
  }

  function closeLightbox() {
    $("lb-stage").innerHTML = "";
    $("lightbox").classList.add("hidden");
    state.lbIndex = -1;
  }

  function navigateLightbox(delta) {
    const next = state.lbIndex + delta;
    if (next >= 0 && next < state.items.length) {
      openLightbox(next);
    }
  }

  async function toggleCurrentFavorite() {
    if (state.lbIndex < 0) return;
    const item = state.items[state.lbIndex];
    const nextFav = !item.isFavorite;
    const res = await apiFetch(`/api/media/${item.id}/favorite`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ isFavorite: nextFav }),
    });
    if (res.ok) {
      item.isFavorite = nextFav;
      $("lb-fav").textContent = nextFav ? "❤️ Đã thích" : "🤍 Yêu thích";
      await loadGallery(true);
    }
  }

  async function restoreCurrentLightboxItem() {
    if (state.lbIndex < 0) return;
    const item = state.items[state.lbIndex];
    const res = await apiFetch("/api/media/batch-restore", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ ids: [item.id] }),
    });
    if (res.ok) {
      closeLightbox();
      await Promise.all([loadGallery(true), loadStats(), loadAlbums()]);
    }
  }

  async function deleteCurrentLightboxItem() {
    if (state.lbIndex < 0) return;
    const item = state.items[state.lbIndex];
    const isTrash = state.mode === "trash";
    const msg = isTrash
      ? `Xóa VĨNH VIỄN "${item.fileName}" khỏi ổ cứng?`
      : `Chuyển "${item.fileName}" vào Thùng rác?`;
    if (!confirm(msg)) return;

    const res = await apiFetch(`/api/media/${item.id}${isTrash ? "?permanent=1" : ""}`, { method: "DELETE" });
    if (res.ok) {
      closeLightbox();
      await Promise.all([loadGallery(true), loadStats(), loadAlbums()]);
    }
  }

  async function loadDrives() {
    try {
      const res = await apiFetch("/api/admin/drives");
      if (!res.ok) return;
      const data = await res.json();
      state.availableDrives = data.drives || [];
      state.selectedVaultPaths = Array.isArray(data.vaultPaths) && data.vaultPaths.length > 0
        ? [...data.vaultPaths]
        : (data.currentVaultPath ? [data.currentVaultPath] : []);
      state.activeWriteVault = data.activeWriteVault || "";
      if (typeof data.minFreeSpaceGb === "number") {
        $("min-free-gb-input").value = String(data.minFreeSpaceGb);
      }
      renderDrivePool();
    } catch {
      // ignore
    }
  }

  function renderDrivePool() {
    const list = $("drives-list");
    list.innerHTML = "";
    for (const d of state.availableDrives) {
      const used = d.totalBytes > 0 ? d.totalBytes - d.freeBytes : 0;
      const pct = d.totalBytes > 0 ? Math.min(100, Math.round((used / d.totalBytes) * 100)) : 0;
      const rootLower = (d.root || "").toLowerCase();
      const matchedIdx = state.selectedVaultPaths.findIndex((p) =>
        p.trim().toLowerCase().startsWith(rootLower)
      );
      const isSelected = matchedIdx >= 0;

      const card = document.createElement("div");
      card.className = `drive-card${isSelected ? " selected" : ""}`;
      card.innerHTML = `
        <div class="drive-top">
          <span class="drive-name">💽 ${escapeHtml(d.name)} (${escapeHtml(d.label)})</span>
          <div class="drive-badges">
            ${isSelected ? `<span class="drive-badge active">#${matchedIdx + 1} Đã chọn</span>` : ""}
            ${d.hasExistingVault ? '<span class="drive-badge vault">Có sẵn Vault</span>' : ""}
          </div>
        </div>
        <div class="progress-track">
          <div class="progress-fill" style="width:${pct}%"></div>
        </div>
        <div class="muted" style="font-size:12px">
          Trống ${formatBytes(d.freeBytes)} / ${formatBytes(d.totalBytes)} • ${escapeHtml(d.format || d.driveType)}
        </div>
      `;
      card.addEventListener("click", () => {
        if (matchedIdx >= 0) {
          if (state.selectedVaultPaths.length <= 1) {
            $("vault-msg").textContent = "Phải giữ lại ít nhất 1 ổ đĩa lưu trữ.";
            $("vault-msg").style.color = "#f87171";
            return;
          }
          state.selectedVaultPaths.splice(matchedIdx, 1);
        } else {
          state.selectedVaultPaths.push(d.suggestedVaultPath);
        }
        renderDrivePool();
      });
      list.appendChild(card);
    }

    const poolList = $("pool-selected-list");
    poolList.innerHTML = "";
    state.selectedVaultPaths.forEach((p, idx) => {
      const isActiveWrite = state.activeWriteVault &&
        p.trim().toLowerCase() === state.activeWriteVault.trim().toLowerCase();
      const row = document.createElement("div");
      row.className = "pool-row";

      const badge = document.createElement("span");
      badge.className = `pool-order-badge${idx === 0 ? " primary" : ""}`;
      badge.textContent = idx === 0 ? "#1 Chính (DB)" : `#${idx + 1} Tràn`;
      row.appendChild(badge);

      const input = document.createElement("input");
      input.type = "text";
      input.value = p;
      input.required = true;
      input.addEventListener("input", (e) => {
        state.selectedVaultPaths[idx] = e.target.value;
      });
      row.appendChild(input);

      if (isActiveWrite) {
        const activeTag = document.createElement("span");
        activeTag.className = "drive-badge active";
        activeTag.textContent = "Đang ghi";
        row.appendChild(activeTag);
      }

      const actions = document.createElement("div");
      actions.className = "pool-row-actions";

      const upBtn = document.createElement("button");
      upBtn.type = "button";
      upBtn.className = "btn btn-ghost btn-sm";
      upBtn.textContent = "↑";
      upBtn.disabled = idx === 0;
      upBtn.addEventListener("click", () => {
        const tmp = state.selectedVaultPaths[idx - 1];
        state.selectedVaultPaths[idx - 1] = state.selectedVaultPaths[idx];
        state.selectedVaultPaths[idx] = tmp;
        renderDrivePool();
      });

      const downBtn = document.createElement("button");
      downBtn.type = "button";
      downBtn.className = "btn btn-ghost btn-sm";
      downBtn.textContent = "↓";
      downBtn.disabled = idx === state.selectedVaultPaths.length - 1;
      downBtn.addEventListener("click", () => {
        const tmp = state.selectedVaultPaths[idx + 1];
        state.selectedVaultPaths[idx + 1] = state.selectedVaultPaths[idx];
        state.selectedVaultPaths[idx] = tmp;
        renderDrivePool();
      });

      const delBtn = document.createElement("button");
      delBtn.type = "button";
      delBtn.className = "btn btn-danger btn-sm";
      delBtn.textContent = "✕";
      delBtn.disabled = state.selectedVaultPaths.length <= 1;
      delBtn.addEventListener("click", () => {
        if (state.selectedVaultPaths.length <= 1) return;
        state.selectedVaultPaths.splice(idx, 1);
        renderDrivePool();
      });

      actions.appendChild(upBtn);
      actions.appendChild(downBtn);
      actions.appendChild(delBtn);
      row.appendChild(actions);
      poolList.appendChild(row);
    });
  }

  async function loadNetworkInfo() {
    try {
      const res = await apiFetch("/api/admin/network-info");
      if (!res.ok) return;
      const info = await res.json();
      const input = $("qr-server-url");
      const current = (input.value || "").trim();
      const isLocal = !current || current.includes("localhost") || current.includes("127.0.0.1");
      if (isLocal && info.recommendedUrl) {
        input.value = info.recommendedUrl;
      }

      const hints = $("qr-net-hints");
      if (!hints) return;
      hints.innerHTML = "";
      if (info.tailscaleUrl) {
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = "net-chip tailscale";
        btn.textContent = `✓ Tailscale: ${info.tailscaleUrl}`;
        btn.addEventListener("click", () => { input.value = info.tailscaleUrl; });
        hints.appendChild(btn);
      }
      for (const lanUrl of info.lanUrls || []) {
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = "net-chip";
        btn.textContent = `LAN: ${lanUrl}`;
        btn.addEventListener("click", () => { input.value = lanUrl; });
        hints.appendChild(btn);
      }
    } catch {
      // ignore
    }
  }

  async function loadStats() {
    try {
      const res = await apiFetch("/api/stats");
      const s = await res.json();
      const online = !!s.storageOnline;
      $("storage-pill").textContent = online ? "Ổ cứng: Online" : "Ổ cứng: Offline";
      $("storage-pill").className = `pill ${online ? "pill-ok" : "pill-off"}`;

      $("stat-online").textContent = online ? "Online" : "Offline";
      $("stat-counts").textContent = `${s.totalPhotos} ảnh / ${s.totalVideos} video / ${s.totalFiles || 0} file`;
      $("stat-used").textContent = formatBytes(s.totalBytes);
      $("stat-ram").textContent = `${(s.workingSetBytes / (1024 * 1024)).toFixed(1)} MB`;
      const extraCount = Array.isArray(s.vaultPaths) && s.vaultPaths.length > 1 ? s.vaultPaths.length - 1 : 0;
      $("stat-vault-path").textContent = extraCount > 0
        ? `${s.vaultPath || "--"} (+${extraCount} ổ dự phòng)`
        : (s.vaultPath || "--");

      if (s.driveTotalBytes > 0) {
        const usedDrive = s.driveTotalBytes - s.driveFreeBytes;
        const pct = Math.min(100, Math.round((usedDrive / s.driveTotalBytes) * 100));
        $("disk-fill").style.width = `${pct}%`;
        $("stat-drive-free").textContent = `Còn trống ${formatBytes(s.driveFreeBytes)} / ${formatBytes(s.driveTotalBytes)}`;
      }
    } catch {
      $("storage-pill").textContent = "Ổ cứng: Offline";
      $("storage-pill").className = "pill pill-off";
    }
  }

  async function loadTokens() {
    try {
      const res = await apiFetch("/api/admin/tokens");
      const data = await res.json();
      const list = $("tokens-list");
      list.innerHTML = "";
      const tokens = data.tokens || [];
      if (tokens.length === 0) {
        list.innerHTML = '<p class="muted">Chưa có thiết bị nào được ghép nối.</p>';
        return;
      }
      for (const t of tokens) {
        const row = document.createElement("div");
        row.className = "token-row";
        row.innerHTML = `
          <div class="token-meta">
            <strong>${escapeHtml(t.name)}</strong>
            <span class="muted">Prefix: <code>${escapeHtml(t.tokenPrefix)}...</code> • Lần cuối: ${t.lastUsedAt ? formatDateTime(t.lastUsedAt) : "Chưa dùng"}</span>
          </div>
          <button class="btn btn-danger btn-sm">Thu hồi</button>
        `;
        row.querySelector("button").addEventListener("click", async () => {
          if (!confirm(`Thu hồi quyền thiết bị "${t.name}"?`)) return;
          await apiFetch(`/api/admin/tokens/${t.id}`, { method: "DELETE" });
          loadTokens();
        });
        list.appendChild(row);
      }
    } catch {
      // ignore
    }
  }

  async function computeSha256Hex(file) {
    if (window.crypto && window.crypto.subtle && file.size <= 128 * 1024 * 1024) {
      const buf = await file.arrayBuffer();
      const digest = await crypto.subtle.digest("SHA-256", buf);
      return Array.from(new Uint8Array(digest))
        .map((b) => b.toString(16).padStart(2, "0"))
        .join("");
    }
    return await computeSha256StreamingJs(file);
  }

  // Pure JS SHA-256 fallback for non-HTTPS Tailscale/LAN origins & large files
  async function computeSha256StreamingJs(file) {
    const K = new Uint32Array([
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]);
    const H = new Uint32Array([
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]);
    const W = new Uint32Array(64);
    const block = new Uint8Array(64);
    let blockLen = 0;

    function processBlock(bytes, offset) {
      for (let i = 0; i < 16; i++) {
        const j = offset + i * 4;
        W[i] = (bytes[j] << 24) | (bytes[j + 1] << 16) | (bytes[j + 2] << 8) | bytes[j + 3];
      }
      for (let i = 16; i < 64; i++) {
        const w15 = W[i - 15], w2 = W[i - 2];
        const s0 = ((w15 >>> 7) | (w15 << 25)) ^ ((w15 >>> 18) | (w15 << 14)) ^ (w15 >>> 3);
        const s1 = ((w2 >>> 17) | (w2 << 15)) ^ ((w2 >>> 19) | (w2 << 13)) ^ (w2 >>> 10);
        W[i] = (W[i - 16] + s0 + W[i - 7] + s1) | 0;
      }
      let [a, b, c, d, e, f, g, h] = H;
      for (let i = 0; i < 64; i++) {
        const S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
        const ch = (e & f) ^ (~e & g);
        const t1 = (h + S1 + ch + K[i] + W[i]) | 0;
        const S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
        const maj = (a & b) ^ (a & c) ^ (b & c);
        const t2 = (S0 + maj) | 0;
        h = g; g = f; f = e; e = (d + t1) | 0;
        d = c; c = b; b = a; a = (t1 + t2) | 0;
      }
      H[0] = (H[0] + a) | 0; H[1] = (H[1] + b) | 0; H[2] = (H[2] + c) | 0; H[3] = (H[3] + d) | 0;
      H[4] = (H[4] + e) | 0; H[5] = (H[5] + f) | 0; H[6] = (H[6] + g) | 0; H[7] = (H[7] + h) | 0;
    }

    const sliceSize = 2 * 1024 * 1024;
    for (let pos = 0; pos < file.size; pos += sliceSize) {
      const chunk = new Uint8Array(await file.slice(pos, Math.min(file.size, pos + sliceSize)).arrayBuffer());
      let idx = 0;
      if (blockLen > 0) {
        const take = Math.min(64 - blockLen, chunk.length);
        block.set(chunk.subarray(0, take), blockLen);
        blockLen += take;
        idx += take;
        if (blockLen === 64) {
          processBlock(block, 0);
          blockLen = 0;
        }
      }
      while (idx + 64 <= chunk.length) {
        processBlock(chunk, idx);
        idx += 64;
      }
      if (idx < chunk.length) {
        block.set(chunk.subarray(idx), 0);
        blockLen = chunk.length - idx;
      }
    }

    block[blockLen++] = 0x80;
    if (blockLen > 56) {
      block.fill(0, blockLen, 64);
      processBlock(block, 0);
      blockLen = 0;
    }
    block.fill(0, blockLen, 56);
    const bitLen = BigInt(file.size) * 8n;
    const view = new DataView(block.buffer);
    view.setUint32(56, Number(bitLen >> 32n), false);
    view.setUint32(60, Number(bitLen & 0xffffffffn), false);
    processBlock(block, 0);

    return Array.from(H).map((v) => (v >>> 0).toString(16).padStart(8, "0")).join("");
  }

  async function uploadFilesFromBrowser(files) {
    const banner = $("upload-banner");
    const statusText = $("upload-status-text");
    const fill = $("upload-progress-fill");
    banner.classList.remove("hidden");

    for (let i = 0; i < files.length; i++) {
      const file = files[i];
      statusText.textContent = `(${i + 1}/${files.length}) Đang tính mã băm ${file.name}...`;
      fill.style.width = "0%";

      try {
        const sha256 = await computeSha256Hex(file);
        const initRes = await apiFetch("/api/uploads/init", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            sha256,
            fileName: file.name,
            fileSize: file.size,
            mimeType: file.type || null,
            takenAt: new Date(file.lastModified).toISOString(),
            albumName: (file.type || "").startsWith("image/") || (file.type || "").startsWith("video/") ? "WebUpload" : "Files",
            deviceName: "Trình duyệt",
          }),
        });
        const initData = await initRes.json();
        if (initData.alreadyExists) {
          fill.style.width = "100%";
          continue;
        }

        const chunkSize = initData.chunkSize || 8 * 1024 * 1024;
        let offset = initData.offset || 0;

        while (offset < file.size) {
          const end = Math.min(file.size, offset + chunkSize);
          const slice = file.slice(offset, end);
          const patchRes = await apiFetch(`/api/uploads/${initData.uploadId}`, {
            method: "PATCH",
            headers: {
              "Upload-Offset": String(offset),
              "Content-Type": "application/octet-stream",
            },
            body: slice,
          });
          if (patchRes.status === 409) {
            const c = await patchRes.json();
            offset = c.expectedOffset;
            continue;
          }
          if (!patchRes.ok) throw new Error("Upload chunk lỗi");
          const pData = await patchRes.json();
          offset = pData.offset;
          const pct = Math.round((offset / file.size) * 100);
          fill.style.width = `${pct}%`;
          statusText.textContent = `(${i + 1}/${files.length}) Đang tải ${file.name} (${pct}%)`;
        }

        await apiFetch(`/api/uploads/${initData.uploadId}/complete`, { method: "POST" });
      } catch (err) {
        alert(`Lỗi tải lên ${file.name}: ${err.message}`);
      }
    }

    statusText.textContent = "Hoàn tất tải lên!";
    setTimeout(() => banner.classList.add("hidden"), 2000);
    await Promise.all([loadGallery(true), loadAlbums(), loadStats()]);
  }

  function escapeHtml(str) {
    return String(str || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  init();
})();

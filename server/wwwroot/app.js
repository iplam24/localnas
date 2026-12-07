(() => {
  const $ = (id) => document.getElementById(id);

  const FOLDER_COLORS = ["#4f46e5", "#06b6d4", "#10b981", "#f59e0b", "#ec4899", "#8b5cf6", "#ef4444", "#64748b"];

  const state = {
    view: "gallery", // gallery | drive | shares | favorites | trash | admin
    items: [],       // items shown in active media view (gallery or current folder)
    nextCursor: null,
    loading: false,
    mediaType: "",   // "" | image | video | file
    album: "",
    search: "",
    lbIndex: -1,
    selectedIds: new Set(),
    selectMode: false,
    gridDensity: localStorage.getItem("upanh_density") || "md",
    theme: localStorage.getItem("upanh_theme") || "dark",

    // Drive folders state
    currentFolderId: null,
    currentFolder: null,
    driveBreadcrumbs: [],
    driveFolders: [],
    driveItems: [],
    flatFolders: [],

    // Network & Admin state
    netInfo: null,
    tunnelStatus: null,
    lastQrToken: "",
    selectedVaultPaths: [],
    availableDrives: [],
    activeWriteVault: "",

    // Modals state
    folderModalMode: "create", // create | edit
    folderModalTargetId: null,
    folderModalColor: FOLDER_COLORS[0],
    pickerMediaIds: [],
    pickerSelectedFolderId: null,
    shareModalMode: "create", // create | edit
    shareModalEditId: null,
    shareModalTargetType: "media",
    shareModalTargetId: null,
    shareModalMediaIds: [],
    shareResultToken: "",
    shareResultId: null,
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

  function escapeHtml(str) {
    return String(str || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function toast(message, kind = "info") {
    const stack = $("toast-stack");
    const el = document.createElement("div");
    el.className = `toast ${kind}`;
    el.textContent = message;
    stack.appendChild(el);
    setTimeout(() => {
      el.style.opacity = "0";
      el.style.transition = "opacity 0.25s";
      setTimeout(() => el.remove(), 260);
    }, 3200);
  }

  function askConfirm(title, message, okLabel = "Xác nhận", danger = true) {
    return new Promise((resolve) => {
      $("confirm-title").textContent = title;
      $("confirm-message").textContent = message;
      const okBtn = $("confirm-ok-btn");
      okBtn.textContent = okLabel;
      okBtn.className = danger ? "btn btn-danger" : "btn btn-primary";
      $("confirm-modal").classList.remove("hidden");

      const cleanup = (result) => {
        $("confirm-modal").classList.add("hidden");
        okBtn.onclick = null;
        $("confirm-cancel-btn").onclick = null;
        resolve(result);
      };
      okBtn.onclick = () => cleanup(true);
      $("confirm-cancel-btn").onclick = () => cleanup(false);
    });
  }

  async function apiFetch(url, options = {}) {
    const res = await fetch(url, { credentials: "same-origin", ...options });
    if (res.status === 401) {
      showLogin();
      throw new Error("Phiên đăng nhập hết hạn.");
    }
    return res;
  }

  function applyTheme(theme) {
    state.theme = theme === "light" ? "light" : "dark";
    document.documentElement.setAttribute("data-theme", state.theme);
    localStorage.setItem("upanh_theme", state.theme);
    $("theme-icon-sun").classList.toggle("hidden", state.theme === "dark");
    $("theme-icon-moon").classList.toggle("hidden", state.theme === "light");
  }

  function applyDensity(density) {
    state.gridDensity = ["sm", "md", "lg"].includes(density) ? density : "md";
    localStorage.setItem("upanh_density", state.gridDensity);
    document.querySelectorAll(".density-btn").forEach((b) => {
      b.classList.toggle("active", b.dataset.density === state.gridDensity);
    });
    const tl = $("gallery-timeline");
    const df = $("drive-files-grid");
    [tl, df].forEach((el) => {
      el.classList.remove("grid-sm", "grid-md", "grid-lg");
      el.classList.add(`grid-${state.gridDensity}`);
    });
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

  function closeMobileSidebar() {
    $("sidebar").classList.remove("open");
    $("sidebar-backdrop").classList.add("hidden");
  }

  function clearSelection() {
    state.selectedIds.clear();
    updateSelectionUI();
  }

  function updateSelectionUI() {
    document.body.classList.toggle("select-mode", state.selectMode || state.selectedIds.size > 0);
    $("select-mode-btn").classList.toggle("btn-primary", state.selectMode);

    document.querySelectorAll(".media-card[data-id]").forEach((card) => {
      const id = Number(card.dataset.id);
      card.classList.toggle("selected", state.selectedIds.has(id));
    });

    const count = state.selectedIds.size;
    const dock = $("selection-dock");
    dock.classList.toggle("hidden", count === 0);
    $("selection-count").textContent = `${count} đã chọn`;

    const isTrash = state.view === "trash";
    const isDrive = state.view === "drive";
    $("dock-share").classList.toggle("hidden", isTrash);
    $("dock-folder").classList.toggle("hidden", isTrash);
    $("dock-remove-folder").classList.toggle("hidden", !isDrive || !state.currentFolderId);
    $("dock-fav").classList.toggle("hidden", isTrash);
    $("dock-download").classList.toggle("hidden", isTrash);
    $("dock-restore").classList.toggle("hidden", !isTrash);
    $("dock-delete").textContent = isTrash ? "Xóa vĩnh viễn" : "Xóa";
  }

  function toggleCardSelection(id) {
    if (state.selectedIds.has(id)) state.selectedIds.delete(id);
    else state.selectedIds.add(id);
    updateSelectionUI();
  }

  function switchView(view) {
    state.view = view;
    closeMobileSidebar();
    clearSelection();

    document.querySelectorAll(".nav-item").forEach((b) => {
      b.classList.toggle("active", b.dataset.view === view);
    });

    const isMediaView = view === "gallery" || view === "favorites" || view === "trash";
    $("view-gallery").classList.toggle("hidden", !isMediaView);
    $("view-drive").classList.toggle("hidden", view !== "drive");
    $("view-shares").classList.toggle("hidden", view !== "shares");
    $("view-admin").classList.toggle("hidden", view !== "admin");
    $("density-control").classList.toggle("hidden", !isMediaView && view !== "drive");
    $("select-mode-btn").classList.toggle("hidden", !isMediaView && view !== "drive");

    const titles = {
      gallery: "Thư viện ảnh & file",
      drive: "Thư mục Drive",
      shares: "Liên kết đã chia sẻ",
      favorites: "Mục yêu thích",
      trash: "Thùng rác",
      admin: "Quản trị & Ổ cứng",
    };
    $("view-title").textContent = titles[view] || "UpAnh Cloud";

    if (isMediaView) {
      $("gallery-filter-group").classList.toggle("hidden", view === "trash");
      $("empty-trash-btn").classList.toggle("hidden", view !== "trash");
      loadGallery(true);
    } else if (view === "drive") {
      loadDriveFolder(state.currentFolderId);
    } else if (view === "shares") {
      loadTunnelStatus();
      loadSharesManager();
    } else if (view === "admin") {
      loadDrives();
      loadStats();
      loadTokens();
      loadNetworkInfo();
      loadTunnelStatus();
    }
  }

  async function init() {
    applyTheme(state.theme);
    applyDensity(state.gridDensity);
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
        switchView("admin");
        return;
      }
      await Promise.all([
        loadAlbums(),
        loadGallery(true),
        loadStats(),
        loadNetworkInfo(),
        loadTunnelStatus(),
        loadDrives(),
        loadSharesBadge(),
        loadFolderBadge(),
      ]);
    } catch {
      showLogin(false);
    }
  }

  function bindEvents() {
    $("toggle-login-pw").addEventListener("click", () => {
      const inp = $("login-password");
      inp.type = inp.type === "password" ? "text" : "password";
    });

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
        switchView("admin");
        return;
      }
      await Promise.all([
        loadAlbums(),
        loadGallery(true),
        loadStats(),
        loadNetworkInfo(),
        loadTunnelStatus(),
        loadDrives(),
        loadSharesBadge(),
        loadFolderBadge(),
      ]);
    });

    $("logout-btn").addEventListener("click", async () => {
      await fetch("/api/auth/logout", { method: "POST", credentials: "same-origin" });
      showLogin(false);
    });

    // Sidebar navigation & mobile drawer
    document.querySelectorAll(".nav-item[data-view]").forEach((btn) => {
      btn.addEventListener("click", () => switchView(btn.dataset.view));
    });
    $("sidebar-storage-card").addEventListener("click", () => switchView("admin"));
    $("open-sidebar-btn").addEventListener("click", () => {
      $("sidebar").classList.add("open");
      $("sidebar-backdrop").classList.remove("hidden");
    });
    $("close-sidebar-btn").addEventListener("click", closeMobileSidebar);
    $("sidebar-backdrop").addEventListener("click", closeMobileSidebar);

    $("theme-toggle-btn").addEventListener("click", () => {
      applyTheme(state.theme === "dark" ? "light" : "dark");
    });

    document.querySelectorAll(".density-btn").forEach((btn) => {
      btn.addEventListener("click", () => applyDensity(btn.dataset.density));
    });

    $("select-mode-btn").addEventListener("click", () => {
      state.selectMode = !state.selectMode;
      if (!state.selectMode) clearSelection();
      else updateSelectionUI();
    });

    // Gallery filters & search
    document.querySelectorAll(".filter-pill").forEach((pill) => {
      pill.addEventListener("click", () => {
        document.querySelectorAll(".filter-pill").forEach((p) => p.classList.remove("active"));
        pill.classList.add("active");
        state.mediaType = pill.dataset.type || "";
        loadGallery(true);
      });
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
        if (state.view === "drive" || state.view === "shares" || state.view === "admin") {
          switchView("gallery");
        } else {
          loadGallery(true);
        }
      }, 280);
    });

    document.addEventListener("keydown", (e) => {
      if (e.key === "/" && !["INPUT", "TEXTAREA", "SELECT"].includes(document.activeElement?.tagName)) {
        if (!$("app-shell").classList.contains("hidden")) {
          e.preventDefault();
          $("search-input").focus();
        }
      }
      if (!$("lightbox").classList.contains("hidden")) {
        if (e.key === "Escape") closeLightbox();
        if (e.key === "ArrowLeft") navigateLightbox(-1);
        if (e.key === "ArrowRight") navigateLightbox(1);
      }
    });

    $("refresh-gallery-btn").addEventListener("click", () => {
      loadAlbums();
      loadGallery(true);
      loadStats();
    });

    $("empty-trash-btn").addEventListener("click", async () => {
      const ok = await askConfirm(
        "Dọn sạch thùng rác?",
        "Toàn bộ ảnh, video và file trong Thùng rác sẽ bị xóa VĨNH VIỄN khỏi ổ cứng và không thể khôi phục.",
        "Xóa vĩnh viễn"
      );
      if (!ok) return;
      const res = await apiFetch("/api/media/trash/empty", { method: "POST" });
      if (res.ok) {
        toast("Đã dọn sạch thùng rác.", "ok");
        await Promise.all([loadGallery(true), loadStats(), loadAlbums()]);
      }
    });

    $("load-more-btn").addEventListener("click", () => loadGallery(false));

    // Uploads (global + inside Drive folder)
    $("web-upload-input").addEventListener("change", async (e) => {
      const files = Array.from(e.target.files || []);
      e.target.value = "";
      const targetFolder = state.view === "drive" ? state.currentFolderId : null;
      if (files.length > 0) await uploadFilesFromBrowser(files, targetFolder);
    });

    $("drive-upload-input").addEventListener("change", async (e) => {
      const files = Array.from(e.target.files || []);
      e.target.value = "";
      if (files.length > 0) await uploadFilesFromBrowser(files, state.currentFolderId);
    });

    let dragCounter = 0;
    window.addEventListener("dragenter", (e) => {
      if ($("app-shell").classList.contains("hidden")) return;
      e.preventDefault();
      dragCounter++;
      const inFolder = state.view === "drive" && state.currentFolderId && state.currentFolder;
      $("drop-title").textContent = inFolder
        ? `Thả file để tải vào thư mục "${state.currentFolder.name}"`
        : "Thả file vào đây để đẩy lên ổ cứng";
      $("drop-overlay").classList.remove("hidden");
    });
    window.addEventListener("dragover", (e) => {
      if ($("app-shell").classList.contains("hidden")) return;
      e.preventDefault();
    });
    window.addEventListener("dragleave", () => {
      dragCounter = Math.max(0, dragCounter - 1);
      if (dragCounter === 0) $("drop-overlay").classList.add("hidden");
    });
    window.addEventListener("drop", async (e) => {
      if ($("app-shell").classList.contains("hidden")) return;
      e.preventDefault();
      dragCounter = 0;
      $("drop-overlay").classList.add("hidden");
      const files = Array.from(e.dataTransfer?.files || []);
      if (files.length > 0) {
        const targetFolder = state.view === "drive" ? state.currentFolderId : null;
        await uploadFilesFromBrowser(files, targetFolder);
      }
    });

    // Selection Dock actions
    $("dock-clear").addEventListener("click", () => {
      state.selectMode = false;
      clearSelection();
    });
    $("dock-select-all").addEventListener("click", () => {
      const source = state.view === "drive" ? state.driveItems : state.items;
      source.forEach((m) => state.selectedIds.add(m.id));
      updateSelectionUI();
    });
    $("dock-share").addEventListener("click", () => {
      const ids = Array.from(state.selectedIds);
      if (ids.length === 0) return;
      if (ids.length === 1) {
        const item = findItemById(ids[0]);
        openShareModal({ targetType: "media", targetId: ids[0], defaultTitle: item?.fileName || `Mục #${ids[0]}` });
      } else {
        openShareModal({
          targetType: "collection",
          mediaIds: ids,
          defaultTitle: `Chia sẻ ${ids.length} tệp đã chọn`,
        });
      }
    });
    $("dock-folder").addEventListener("click", () => {
      const ids = Array.from(state.selectedIds);
      if (ids.length > 0) openFolderPickerModal(ids);
    });
    $("dock-remove-folder").addEventListener("click", async () => {
      if (!state.currentFolderId) return;
      const ids = Array.from(state.selectedIds);
      if (ids.length === 0) return;
      const res = await apiFetch(`/api/folders/${state.currentFolderId}/items/remove`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ mediaIds: ids }),
      });
      if (res.ok) {
        toast(`Đã gỡ ${ids.length} mục khỏi thư mục.`, "ok");
        clearSelection();
        await Promise.all([loadDriveFolder(state.currentFolderId), loadFolderBadge()]);
      }
    });
    $("dock-fav").addEventListener("click", async () => {
      const ids = Array.from(state.selectedIds);
      await Promise.all(ids.map((id) =>
        apiFetch(`/api/media/${id}/favorite`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ isFavorite: true }),
        })
      ));
      toast(`Đã đánh dấu yêu thích ${ids.length} mục.`, "ok");
      clearSelection();
      if (state.view === "drive") loadDriveFolder(state.currentFolderId);
      else loadGallery(true);
      loadStats();
    });
    $("dock-download").addEventListener("click", async () => {
      const ids = Array.from(state.selectedIds);
      if (ids.length === 0) return;
      if (ids.length === 1) {
        window.open(`/api/media/${ids[0]}/file?download=1`, "_blank");
        return;
      }
      await downloadZipFromServer({ mediaIds: ids, name: `upanh-${ids.length}-files` });
    });
    $("dock-restore").addEventListener("click", async () => {
      const ids = Array.from(state.selectedIds);
      if (ids.length === 0) return;
      const res = await apiFetch("/api/media/batch-restore", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ids }),
      });
      if (res.ok) {
        toast(`Đã khôi phục ${ids.length} mục.`, "ok");
        clearSelection();
        await Promise.all([loadGallery(true), loadStats()]);
      }
    });
    $("dock-delete").addEventListener("click", async () => {
      const ids = Array.from(state.selectedIds);
      if (ids.length === 0) return;
      const permanent = state.view === "trash";
      const ok = await askConfirm(
        permanent ? "Xóa vĩnh viễn?" : "Chuyển vào Thùng rác?",
        permanent
          ? `Xóa VĨNH VIỄN ${ids.length} mục khỏi ổ cứng? Không thể hoàn tác.`
          : `Chuyển ${ids.length} mục đã chọn vào Thùng rác?`,
        permanent ? "Xóa vĩnh viễn" : "Chuyển thùng rác"
      );
      if (!ok) return;
      const res = await apiFetch("/api/media/batch-delete", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ids, permanent }),
      });
      if (res.ok) {
        toast(permanent ? `Đã xóa vĩnh viễn ${ids.length} mục.` : `Đã chuyển ${ids.length} mục vào Thùng rác.`, "ok");
        clearSelection();
        if (state.view === "drive") await loadDriveFolder(state.currentFolderId);
        else await loadGallery(true);
        await Promise.all([loadStats(), loadAlbums()]);
      }
    });

    // Drive Folder actions
    const openCreateHere = () => openFolderModal("create", state.currentFolderId);
    $("sidebar-new-folder-btn").addEventListener("click", () => openFolderModal("create", state.view === "drive" ? state.currentFolderId : null));
    $("drive-new-folder-btn").addEventListener("click", openCreateHere);
    $("drive-empty-create-btn").addEventListener("click", openCreateHere);
    $("drive-share-folder-btn").addEventListener("click", () => {
      if (!state.currentFolder) return;
      openShareModal({
        targetType: "folder",
        targetId: state.currentFolder.id,
        defaultTitle: state.currentFolder.name,
      });
    });
    $("drive-zip-folder-btn").addEventListener("click", () => {
      if (!state.currentFolder) return;
      downloadZipFromServer({ folderId: state.currentFolder.id, name: state.currentFolder.name });
    });

    // Folder Modal
    renderColorSwatches();
    $("folder-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const name = $("folder-name-input").value.trim();
      if (!name) return;
      const btn = $("folder-submit-btn");
      btn.disabled = true;
      try {
        if (state.folderModalMode === "create") {
          const res = await apiFetch("/api/folders", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({
              name,
              parentId: state.folderModalTargetId,
              color: state.folderModalColor,
            }),
          });
          if (!res.ok) {
            const err = await res.json().catch(() => ({}));
            toast(err.error || "Không tạo được thư mục.", "err");
            return;
          }
          toast(`Đã tạo thư mục "${name}".`, "ok");
          $("folder-modal").classList.add("hidden");
          switchView("drive");
        } else {
          const res = await apiFetch(`/api/folders/${state.folderModalTargetId}`, {
            method: "PATCH",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ name, color: state.folderModalColor }),
          });
          if (!res.ok) {
            const err = await res.json().catch(() => ({}));
            toast(err.error || "Không cập nhật được thư mục.", "err");
            return;
          }
          toast(`Đã cập nhật thư mục "${name}".`, "ok");
          $("folder-modal").classList.add("hidden");
          await loadDriveFolder(state.currentFolderId);
        }
        loadFolderBadge();
      } finally {
        btn.disabled = false;
      }
    });

    // Picker Modal
    $("picker-quick-create-btn").addEventListener("click", async () => {
      const inp = $("picker-new-name");
      const name = inp.value.trim();
      if (!name) return;
      const res = await apiFetch("/api/folders", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ name, color: FOLDER_COLORS[0] }),
      });
      if (res.ok) {
        const d = await res.json();
        inp.value = "";
        state.pickerSelectedFolderId = d.folder?.id || null;
        await refreshPickerFolders();
        loadFolderBadge();
      }
    });

    $("picker-confirm-btn").addEventListener("click", async () => {
      if (!state.pickerSelectedFolderId || state.pickerMediaIds.length === 0) {
        toast("Hãy chọn một thư mục đích.", "err");
        return;
      }
      const res = await apiFetch(`/api/folders/${state.pickerSelectedFolderId}/items`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ mediaIds: state.pickerMediaIds }),
      });
      if (res.ok) {
        const d = await res.json();
        toast(`Đã thêm ${d.added || 0} mục vào thư mục.`, "ok");
        $("picker-modal").classList.add("hidden");
        clearSelection();
        if (state.view === "drive") loadDriveFolder(state.currentFolderId);
        loadFolderBadge();
      }
    });

    // Share Modal
    $("share-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const title = $("share-title-input").value.trim();
      const description = $("share-desc-input").value.trim();
      const password = $("share-pw-input").value;
      const clearPassword = $("share-clear-pw").checked;
      const expVal = $("share-expiry-select").value;
      const allowDownload = $("share-allow-dl").checked;
      const btn = $("share-submit-btn");
      btn.disabled = true;

      try {
        let res;
        if (state.shareModalMode === "edit" && state.shareModalEditId) {
          const payload = {
            title,
            description,
            password: password || null,
            clearPassword,
            allowDownload,
          };
          if (expVal === "0") payload.clearExpiry = true;
          else if (expVal !== "keep") payload.expiresInHours = Number(expVal);

          res = await apiFetch(`/api/shares/${state.shareModalEditId}`, {
            method: "PATCH",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(payload),
          });
        } else {
          const payload = {
            targetType: state.shareModalTargetType,
            targetId: state.shareModalTargetId,
            mediaIds: state.shareModalMediaIds,
            title,
            description: description || null,
            password: password || null,
            allowDownload,
            expiresInHours: expVal === "0" || expVal === "keep" ? null : Number(expVal),
          };
          res = await apiFetch("/api/shares", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(payload),
          });
        }

        const data = await res.json().catch(() => ({}));
        if (!res.ok) {
          toast(data.error || "Không tạo được liên kết chia sẻ.", "err");
          return;
        }

        const share = data.share;
        state.shareResultToken = share.token;
        state.shareResultId = share.id;
        state.shareModalMode = "edit";
        state.shareModalEditId = share.id;
        $("share-submit-btn").textContent = "Cập nhật cấu hình chia sẻ";
        $("share-clear-pw-wrap").classList.remove("hidden");
        $("share-pw-input").value = "";

        await showShareResultPanel(share.id, share.token);
        toast("Liên kết chia sẻ đã sẵn sàng!", "ok");
        loadSharesBadge();
        if (state.view === "shares") loadSharesManager();
        if (state.view === "drive") loadDriveFolder(state.currentFolderId);
      } finally {
        btn.disabled = false;
      }
    });

    $("share-copy-url-btn").addEventListener("click", async () => {
      const url = $("share-full-url").value.trim();
      if (!url) return;
      await copyText(url);
      toast("Đã sao chép liên kết chia sẻ!", "ok");
    });

    $("share-full-url").addEventListener("input", () => {
      $("share-open-url-btn").href = $("share-full-url").value.trim() || "#";
    });

    $("refresh-shares-btn").addEventListener("click", () => {
      loadTunnelStatus();
      loadSharesManager();
    });

    $("shares-tunnel-toggle-btn").addEventListener("click", togglePublicTunnel);
    $("admin-tunnel-toggle-btn").addEventListener("click", togglePublicTunnel);
    $("share-enable-public-btn").addEventListener("click", async () => {
      await togglePublicTunnel();
      if (state.shareResultId && state.shareResultToken) {
        await showShareResultPanel(state.shareResultId, state.shareResultToken);
      }
    });

    $("tunnel-config-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const customPublicUrl = $("tunnel-custom-url").value.trim();
      const shareOnly = $("tunnel-share-only").checked;
      const msg = $("tunnel-msg");
      msg.textContent = "Đang lưu cấu hình Public Internet...";
      msg.style.color = "var(--muted)";
      const res = await apiFetch("/api/tunnel/config", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ customPublicUrl, shareOnly }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) {
        msg.textContent = data.error || "Lưu thất bại.";
        msg.style.color = "#f87171";
        return;
      }
      state.tunnelStatus = data;
      renderTunnelStatus();
      msg.textContent = "Đã lưu cấu hình Public Internet.";
      msg.style.color = "#34d399";
      toast("Đã cập nhật cấu hình Public Internet!", "ok");
    });

    // Close modals
    document.querySelectorAll(".modal-close").forEach((btn) => {
      btn.addEventListener("click", () => {
        const target = btn.dataset.close;
        if (target) $(target).classList.add("hidden");
      });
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
        msg.style.color = "#34d399";
        toast("Đã cập nhật danh sách ổ đĩa!", "ok");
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
      toast(`Đã đưa ${data.queued || 0} ảnh vào hàng đợi.`, "ok");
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
        toast(data.error || "Không tạo được mã QR", "err");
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
      await copyText(state.lastQrToken);
      toast("Đã sao chép token thiết bị!", "ok");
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
      msg.style.color = "#34d399";
    });

    // Lightbox
    $("lb-close").addEventListener("click", closeLightbox);
    $("lb-prev").addEventListener("click", () => navigateLightbox(-1));
    $("lb-next").addEventListener("click", () => navigateLightbox(1));
    $("lb-share").addEventListener("click", () => {
      const item = currentLightboxItem();
      if (item) openShareModal({ targetType: "media", targetId: item.id, defaultTitle: item.fileName });
    });
    $("lb-folder").addEventListener("click", () => {
      const item = currentLightboxItem();
      if (item) openFolderPickerModal([item.id]);
    });
    $("lb-fav").addEventListener("click", toggleCurrentFavorite);
    $("lb-restore").addEventListener("click", restoreCurrentLightboxItem);
    $("lb-delete").addEventListener("click", deleteCurrentLightboxItem);
  }

  function findItemById(id) {
    const source = state.view === "drive" ? state.driveItems : state.items;
    return source.find((x) => x.id === id) || state.items.find((x) => x.id === id);
  }

  function currentLightboxList() {
    return state.view === "drive" ? state.driveItems : state.items;
  }

  function currentLightboxItem() {
    const list = currentLightboxList();
    return state.lbIndex >= 0 && state.lbIndex < list.length ? list[state.lbIndex] : null;
  }

  async function copyText(text) {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(text);
    } else {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.style.position = "fixed";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.select();
      document.execCommand("copy");
      ta.remove();
    }
  }

  async function downloadZipFromServer(payload) {
    toast("Đang đóng gói tệp thành ZIP...");
    const res = await apiFetch("/api/media/download-zip", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    });
    if (!res.ok) {
      const err = await res.json().catch(() => ({}));
      toast(err.error || "Không tạo được file ZIP.", "err");
      return;
    }
    const blob = await res.blob();
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `${(payload.name || "upanh-files").replace(/[\\/:*?"<>|]/g, "_")}.zip`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 4000);
  }

  // ========== Gallery ==========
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
      if (state.view === "favorites") params.set("favorite", "1");
      if (state.view === "trash") params.set("trash", "1");
      if (state.view !== "trash" && state.mediaType) params.set("type", state.mediaType);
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

      renderTimelineItems(newItems, startIndex);
    } finally {
      state.loading = false;
    }
  }

  function renderTimelineItems(newItems, startIndex) {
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

        const row = document.createElement("div");
        row.className = "day-header-row";
        const h = document.createElement("h3");
        h.className = "day-header";
        h.innerHTML = `<span>${escapeHtml(formatDayLabel(item.takenAt))}</span>`;

        const selBtn = document.createElement("button");
        selBtn.type = "button";
        selBtn.className = "day-select-btn";
        selBtn.textContent = "Chọn ngày này";
        selBtn.addEventListener("click", () => {
          const cards = section.querySelectorAll(".media-card[data-id]");
          const ids = Array.from(cards).map((c) => Number(c.dataset.id));
          const allSelected = ids.every((id) => state.selectedIds.has(id));
          ids.forEach((id) => (allSelected ? state.selectedIds.delete(id) : state.selectedIds.add(id)));
          updateSelectionUI();
        });

        row.appendChild(h);
        row.appendChild(selBtn);
        currentGrid = document.createElement("div");
        currentGrid.className = "media-grid";
        section.appendChild(row);
        section.appendChild(currentGrid);
        timeline.appendChild(section);
      }

      currentGrid.appendChild(buildMediaCard(item, idx));
    });
  }

  function buildMediaCard(item, indexInList) {
    const card = document.createElement("div");
    card.className = `media-card${state.selectedIds.has(item.id) ? " selected" : ""}`;
    card.dataset.id = String(item.id);
    card.addEventListener("click", (e) => {
      if (e.target.closest(".card-check") || e.target.closest(".card-quick-actions")) return;
      if (state.selectMode || state.selectedIds.size > 0 || e.ctrlKey || e.metaKey) {
        toggleCardSelection(item.id);
        return;
      }
      openLightbox(indexInList);
    });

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
      fb.textContent = item.fileName;
      card.appendChild(fb);
    }

    const overlay = document.createElement("div");
    overlay.className = "card-overlay";
    card.appendChild(overlay);

    const check = document.createElement("button");
    check.type = "button";
    check.className = "card-check";
    check.title = "Chọn mục";
    check.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3"><polyline points="20 6 9 17 4 12"/></svg>';
    check.addEventListener("click", (e) => {
      e.stopPropagation();
      toggleCardSelection(item.id);
    });
    card.appendChild(check);

    if (state.view !== "trash") {
      const quick = document.createElement("div");
      quick.className = "card-quick-actions";

      const shareBtn = document.createElement("button");
      shareBtn.type = "button";
      shareBtn.className = "card-mini-btn";
      shareBtn.title = "Chia sẻ link";
      shareBtn.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="18" cy="5" r="3"/><circle cx="6" cy="12" r="3"/><circle cx="18" cy="19" r="3"/><line x1="8.59" y1="13.51" x2="15.42" y2="17.49"/><line x1="15.41" y1="6.51" x2="8.59" y2="10.49"/></svg>';
      shareBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        openShareModal({ targetType: "media", targetId: item.id, defaultTitle: item.fileName });
      });

      const favBtn = document.createElement("button");
      favBtn.type = "button";
      favBtn.className = `card-mini-btn${item.isFavorite ? " fav-on" : ""}`;
      favBtn.title = item.isFavorite ? "Bỏ yêu thích" : "Yêu thích";
      favBtn.innerHTML = `<svg viewBox="0 0 24 24" fill="${item.isFavorite ? "currentColor" : "none"}" stroke="currentColor" stroke-width="2"><path d="M20.84 4.61a5.5 5.5 0 0 0-7.78 0L12 5.67l-1.06-1.06a5.5 5.5 0 0 0-7.78 7.78l1.06 1.06L12 21.23l7.78-7.78 1.06-1.06a5.5 5.5 0 0 0 0-7.78z"/></svg>`;
      favBtn.addEventListener("click", async (e) => {
        e.stopPropagation();
        const nextFav = !item.isFavorite;
        const res = await apiFetch(`/api/media/${item.id}/favorite`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ isFavorite: nextFav }),
        });
        if (res.ok) {
          item.isFavorite = nextFav;
          const parent = card.parentElement;
          if (parent) parent.replaceChild(buildMediaCard(item, indexInList), card);
          loadStats();
        }
      });

      quick.appendChild(shareBtn);
      quick.appendChild(favBtn);
      card.appendChild(quick);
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
      fav.innerHTML = '<svg viewBox="0 0 24 24"><path d="M20.84 4.61a5.5 5.5 0 0 0-7.78 0L12 5.67l-1.06-1.06a5.5 5.5 0 0 0-7.78 7.78l1.06 1.06L12 21.23l7.78-7.78 1.06-1.06a5.5 5.5 0 0 0 0-7.78z"/></svg>';
      card.appendChild(fav);
    }

    return card;
  }

  // ========== Drive Folders ==========
  async function loadFolderBadge() {
    try {
      const res = await apiFetch("/api/folders?flat=1");
      if (!res.ok) return;
      const data = await res.json();
      state.flatFolders = data.folders || [];
      const badge = $("nav-badge-folders");
      badge.textContent = String(state.flatFolders.length);
      badge.classList.toggle("hidden", state.flatFolders.length === 0);
    } catch {
      // ignore
    }
  }

  async function loadDriveFolder(folderId) {
    state.currentFolderId = folderId || null;
    clearSelection();
    const url = folderId ? `/api/folders/${folderId}` : "/api/folders";
    const res = await apiFetch(url);
    if (!res.ok) {
      state.currentFolderId = null;
      return;
    }
    const data = await res.json();
    state.currentFolder = data.folder || null;
    state.driveBreadcrumbs = data.breadcrumbs || [];
    state.driveFolders = data.folders || [];
    state.driveItems = data.items || [];

    const inSubfolder = !!state.currentFolder;
    $("drive-upload-label").classList.toggle("hidden", !inSubfolder);
    $("drive-share-folder-btn").classList.toggle("hidden", !inSubfolder);
    $("drive-zip-folder-btn").classList.toggle("hidden", !inSubfolder || state.driveItems.length === 0);

    // Render breadcrumbs
    const bc = $("drive-breadcrumbs");
    bc.innerHTML = "";
    state.driveBreadcrumbs.forEach((b, idx) => {
      if (idx > 0) {
        const sep = document.createElement("span");
        sep.className = "crumb-sep";
        sep.textContent = "/";
        bc.appendChild(sep);
      }
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `crumb-btn${idx === state.driveBreadcrumbs.length - 1 ? " current" : ""}`;
      btn.textContent = b.name;
      btn.addEventListener("click", () => loadDriveFolder(b.id));
      bc.appendChild(btn);
    });

    // Render subfolders
    const folderSec = $("drive-folders-section");
    const folderGrid = $("drive-folders-grid");
    folderGrid.innerHTML = "";
    folderSec.classList.toggle("hidden", state.driveFolders.length === 0);
    state.driveFolders.forEach((f) => {
      const card = document.createElement("div");
      card.className = "folder-card";
      card.addEventListener("click", (e) => {
        if (e.target.closest(".folder-hover-actions")) return;
        loadDriveFolder(f.id);
      });

      const cover = document.createElement("div");
      const previews = f.previewMediaIds || [];
      cover.className = `folder-cover${previews.length === 1 ? " single" : ""}`;
      if (previews.length > 0) {
        previews.slice(0, 4).forEach((mid) => {
          const img = document.createElement("img");
          img.loading = "lazy";
          img.src = `/api/media/${mid}/thumb`;
          img.alt = f.name;
          cover.appendChild(img);
        });
      } else {
        const empty = document.createElement("div");
        empty.className = "folder-cover-empty";
        empty.innerHTML = `<svg viewBox="0 0 24 24" fill="${escapeHtml(f.color)}" stroke="none"><path d="M10 4H4c-1.1 0-2 .9-2 2v12c0 1.1.9 2 2 2h16c1.1 0 2-.9 2-2V8c0-1.1-.9-2-2-2h-8l-2-2z"/></svg>`;
        cover.appendChild(empty);
      }
      card.appendChild(cover);

      const accent = document.createElement("div");
      accent.className = "folder-accent-bar";
      accent.style.background = f.color || "#4f46e5";
      card.appendChild(accent);

      const body = document.createElement("div");
      body.className = "folder-body";
      body.innerHTML = `
        <div class="folder-title-row">
          <span class="folder-name">${escapeHtml(f.name)}</span>
          ${f.activeShareToken ? '<span class="share-pill">Đang share</span>' : ""}
        </div>
        <div class="folder-meta">
          <span>${f.itemCount} mục</span>
          ${f.subfolderCount > 0 ? `<span>• ${f.subfolderCount} thư mục con</span>` : ""}
        </div>
      `;
      card.appendChild(body);

      const hover = document.createElement("div");
      hover.className = "folder-hover-actions";

      const shareBtn = document.createElement("button");
      shareBtn.type = "button";
      shareBtn.className = "card-mini-btn";
      shareBtn.title = "Chia sẻ thư mục";
      shareBtn.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="18" cy="5" r="3"/><circle cx="6" cy="12" r="3"/><circle cx="18" cy="19" r="3"/><line x1="8.59" y1="13.51" x2="15.42" y2="17.49"/><line x1="15.41" y1="6.51" x2="8.59" y2="10.49"/></svg>';
      shareBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        openShareModal({ targetType: "folder", targetId: f.id, defaultTitle: f.name });
      });

      const editBtn = document.createElement("button");
      editBtn.type = "button";
      editBtn.className = "card-mini-btn";
      editBtn.title = "Đổi tên / màu";
      editBtn.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M12 20h9"/><path d="M16.5 3.5a2.121 2.121 0 0 1 3 3L7 19l-4 1 1-4L16.5 3.5z"/></svg>';
      editBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        openFolderModal("edit", f.id, f.name, f.color);
      });

      const delBtn = document.createElement("button");
      delBtn.type = "button";
      delBtn.className = "card-mini-btn";
      delBtn.title = "Xóa thư mục";
      delBtn.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><polyline points="3 6 5 6 21 6"/><path d="M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6"/></svg>';
      delBtn.addEventListener("click", async (e) => {
        e.stopPropagation();
        const ok = await askConfirm(
          `Xóa thư mục "${f.name}"?`,
          "Thư mục và các link chia sẻ của thư mục này sẽ bị xóa. Ảnh/file gốc trong Thư viện vẫn được giữ nguyên.",
          "Xóa thư mục"
        );
        if (!ok) return;
        const r = await apiFetch(`/api/folders/${f.id}`, { method: "DELETE" });
        if (r.ok) {
          toast(`Đã xóa thư mục "${f.name}".`, "ok");
          await Promise.all([loadDriveFolder(state.currentFolderId), loadFolderBadge(), loadSharesBadge()]);
        }
      });

      hover.appendChild(shareBtn);
      hover.appendChild(editBtn);
      hover.appendChild(delBtn);
      card.appendChild(hover);
      folderGrid.appendChild(card);
    });

    // Render files in folder
    const filesSec = $("drive-files-section");
    const filesGrid = $("drive-files-grid");
    filesGrid.innerHTML = "";
    filesSec.classList.toggle("hidden", state.driveItems.length === 0);
    state.driveItems.forEach((item, idx) => {
      filesGrid.appendChild(buildMediaCard(item, idx));
    });

    const isEmpty = state.driveFolders.length === 0 && state.driveItems.length === 0;
    $("drive-empty").classList.toggle("hidden", !isEmpty);
    $("drive-empty-title").textContent = inSubfolder
      ? `Thư mục "${state.currentFolder.name}" đang trống`
      : "Bạn chưa tạo thư mục Drive nào";
  }

  function renderColorSwatches() {
    const wrap = $("folder-color-swatches");
    wrap.innerHTML = "";
    FOLDER_COLORS.forEach((c) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `swatch-btn${state.folderModalColor === c ? " active" : ""}`;
      btn.style.background = c;
      btn.addEventListener("click", () => {
        state.folderModalColor = c;
        renderColorSwatches();
      });
      wrap.appendChild(btn);
    });
  }

  function openFolderModal(mode, targetId, currentName = "", currentColor = FOLDER_COLORS[0]) {
    state.folderModalMode = mode;
    state.folderModalTargetId = targetId || null;
    state.folderModalColor = currentColor || FOLDER_COLORS[0];
    $("folder-modal-title").textContent = mode === "create" ? "Tạo thư mục Drive mới" : "Chỉnh sửa thư mục";
    $("folder-name-input").value = currentName || "";
    $("folder-submit-btn").textContent = mode === "create" ? "Tạo thư mục" : "Lưu thay đổi";
    renderColorSwatches();
    $("folder-modal").classList.remove("hidden");
    setTimeout(() => $("folder-name-input").focus(), 40);
  }

  async function openFolderPickerModal(mediaIds) {
    state.pickerMediaIds = mediaIds;
    state.pickerSelectedFolderId = null;
    $("picker-subtitle").textContent = `Chọn thư mục để thêm ${mediaIds.length} mục đã chọn:`;
    $("picker-modal").classList.remove("hidden");
    await refreshPickerFolders();
  }

  async function refreshPickerFolders() {
    const res = await apiFetch("/api/folders?flat=1");
    if (!res.ok) return;
    const data = await res.json();
    const list = $("picker-folder-list");
    const folders = data.folders || [];
    list.innerHTML = "";
    if (folders.length === 0) {
      list.innerHTML = '<div class="muted" style="padding:12px;text-align:center">Chưa có thư mục nào. Hãy tạo nhanh ở ô phía trên!</div>';
      return;
    }

    const byId = new Map(folders.map((f) => [f.id, f]));
    const fullPath = (f) => {
      const names = [f.name];
      let cur = f;
      let guard = 0;
      while (cur.parentId && byId.has(cur.parentId) && guard++ < 15) {
        cur = byId.get(cur.parentId);
        names.unshift(cur.name);
      }
      return names.join(" / ");
    };

    folders
      .map((f) => ({ f, path: fullPath(f) }))
      .sort((a, b) => a.path.localeCompare(b.path, "vi"))
      .forEach(({ f, path }) => {
        const row = document.createElement("div");
        row.className = `picker-row${state.pickerSelectedFolderId === f.id ? " selected" : ""}`;
        row.innerHTML = `
          <span class="picker-dot" style="background:${escapeHtml(f.color)}"></span>
          <strong style="flex:1;font-size:13.5px">${escapeHtml(path)}</strong>
          <span class="muted" style="font-size:12px">${f.itemCount} mục</span>
        `;
        row.addEventListener("click", () => {
          state.pickerSelectedFolderId = f.id;
          refreshPickerFolders();
        });
        list.appendChild(row);
      });
  }

  // ========== Shares ==========
  async function loadSharesBadge() {
    try {
      const res = await apiFetch("/api/shares");
      if (!res.ok) return;
      const data = await res.json();
      const activeCount = (data.shares || []).filter((s) => s.isActive).length;
      const badge = $("nav-badge-shares");
      badge.textContent = String(activeCount);
      badge.classList.toggle("hidden", activeCount === 0);
    } catch {
      // ignore
    }
  }

  function buildShareUrlWithOrigin(baseOrigin, token) {
    return `${baseOrigin.replace(/\/$/, "")}/s/${token}`;
  }

  function getRecommendedShareOrigin() {
    return state.tunnelStatus?.effectivePublicUrl || state.netInfo?.tailscaleUrl || state.netInfo?.recommendedUrl || window.location.origin;
  }

  async function loadTunnelStatus() {
    try {
      const res = await apiFetch("/api/tunnel/status");
      if (!res.ok) return;
      state.tunnelStatus = await res.json();
      renderTunnelStatus();
    } catch {
      // ignore
    }
  }

  function renderTunnelStatus() {
    const t = state.tunnelStatus;
    const activeUrl = t?.effectivePublicUrl || null;
    const isRunning = !!activeUrl;

    const banner = $("shares-tunnel-banner");
    if (banner) {
      banner.classList.toggle("online", isRunning);
      $("shares-tunnel-dot").className = `status-dot ${isRunning ? "ok" : "off"}`;
      $("shares-tunnel-title").textContent = isRunning
        ? `Public Internet đang bật: ${activeUrl}`
        : "Chia sẻ Public Internet đang tắt";
      $("shares-tunnel-sub").textContent = isRunning
        ? "Mọi link chia sẻ /s/... gửi đi lúc này người lạ mở được ngay bằng 4G/Wi-Fi (không cần Tailscale)."
        : "Link hiện dùng nội bộ / Tailscale. Bấm Bật Public Internet để cấp link công khai cho người ngoài.";
      const sBtn = $("shares-tunnel-toggle-btn");
      sBtn.textContent = t?.running ? "Tắt Public Internet" : "Bật Public Internet";
      sBtn.className = t?.running ? "btn btn-danger btn-sm" : "btn btn-primary btn-sm";
    }

    const aDot = $("admin-tunnel-dot");
    if (aDot) {
      aDot.className = `status-dot ${isRunning ? "ok" : "off"}`;
      $("admin-tunnel-status-text").textContent = isRunning
        ? `Đang mở Public: ${activeUrl}`
        : "Đang tắt (chỉ dùng nội bộ / Tailscale)";
      const aBtn = $("admin-tunnel-toggle-btn");
      aBtn.textContent = t?.running ? "Tắt Public" : "Bật Public Internet";
      aBtn.className = t?.running ? "btn btn-danger btn-sm" : "btn btn-primary btn-sm";
      if (t) {
        $("tunnel-custom-url").value = t.customPublicUrl || "";
        $("tunnel-share-only").checked = t.shareOnly !== false;
      }
    }

    const cta = $("share-public-cta");
    if (cta) {
      cta.classList.toggle("online", isRunning);
      $("share-public-cta-text").textContent = isRunning
        ? "🌐 Link Public Internet đang bật — ai cũng mở được!"
        : "⚠️ Đang dùng nội bộ/Tailscale — người ngoài không mở được.";
      const mBtn = $("share-enable-public-btn");
      mBtn.textContent = t?.running ? "Đang bật Public" : "Bật Public Internet";
      mBtn.disabled = !!t?.running;
      mBtn.classList.toggle("hidden", !!t?.running);
    }
  }

  async function togglePublicTunnel() {
    const running = !!state.tunnelStatus?.running;
    const btns = [$("shares-tunnel-toggle-btn"), $("admin-tunnel-toggle-btn"), $("share-enable-public-btn")].filter(Boolean);
    btns.forEach((b) => { b.disabled = true; });

    try {
      if (running) {
        const res = await apiFetch("/api/tunnel/stop", { method: "POST" });
        state.tunnelStatus = await res.json();
        renderTunnelStatus();
        toast("Đã tắt Public Tunnel.", "info");
      } else {
        toast("Đang khởi tạo đường hầm Public Internet (chờ vài giây)...");
        const res = await apiFetch("/api/tunnel/start", { method: "POST" });
        const data = await res.json().catch(() => ({}));
        if (!res.ok) {
          toast(data.error || "Không mở được Public Tunnel.", "err");
          if (data.status) {
            state.tunnelStatus = data.status;
            renderTunnelStatus();
          }
          return;
        }
        state.tunnelStatus = data;
        renderTunnelStatus();
        toast(`Đã mở Public Internet: ${data.effectivePublicUrl}`, "ok");
      }
      if (state.view === "shares") loadSharesManager();
    } catch (err) {
      toast(`Lỗi Public Tunnel: ${err.message}`, "err");
    } finally {
      btns.forEach((b) => { b.disabled = false; });
      renderTunnelStatus();
    }
  }

  function openShareModal({ mode = "create", editShare = null, targetType, targetId = null, mediaIds = [], defaultTitle = "" }) {
    state.shareModalMode = mode;
    state.shareModalEditId = editShare ? editShare.id : null;
    state.shareModalTargetType = targetType;
    state.shareModalTargetId = targetId;
    state.shareModalMediaIds = mediaIds;
    state.shareResultToken = editShare ? editShare.token : "";
    state.shareResultId = editShare ? editShare.id : null;

    const targetLabels = {
      media: "Tệp đơn lẻ",
      folder: "Thư mục Drive (bao gồm các thư mục con)",
      collection: `Bộ sưu tập (${mediaIds.length} mục đã chọn)`,
    };

    if (mode === "edit" && editShare) {
      $("share-modal-title").textContent = "Chỉnh sửa liên kết chia sẻ";
      $("share-modal-target").textContent = `${editShare.targetType === "folder" ? "Thư mục" : editShare.targetType === "collection" ? "Bộ sưu tập" : "Tệp"}: ${editShare.targetName}`;
      $("share-title-input").value = editShare.title || "";
      $("share-desc-input").value = editShare.description || "";
      $("share-pw-input").value = "";
      $("share-clear-pw").checked = false;
      $("share-clear-pw-wrap").classList.toggle("hidden", !editShare.hasPassword);
      $("share-allow-dl").checked = !!editShare.allowDownload;
      $("share-expiry-select").value = "keep";
      $("share-submit-btn").textContent = "Lưu thay đổi";
      showShareResultPanel(editShare.id, editShare.token);
    } else {
      $("share-modal-title").textContent = "Tạo liên kết chia sẻ mới";
      $("share-modal-target").textContent = targetLabels[targetType] || "";
      $("share-title-input").value = defaultTitle || "";
      $("share-desc-input").value = "";
      $("share-pw-input").value = "";
      $("share-clear-pw").checked = false;
      $("share-clear-pw-wrap").classList.add("hidden");
      $("share-allow-dl").checked = true;
      $("share-expiry-select").value = "0";
      $("share-submit-btn").textContent = "Tạo liên kết chia sẻ";
      $("share-result-panel").classList.add("hidden");
    }

    $("share-modal").classList.remove("hidden");
  }

  async function showShareResultPanel(shareId, token) {
    $("share-result-panel").classList.remove("hidden");
    renderTunnelStatus();
    const defaultOrigin = getRecommendedShareOrigin();
    const initialUrl = buildShareUrlWithOrigin(defaultOrigin, token);
    $("share-full-url").value = initialUrl;
    $("share-open-url-btn").href = initialUrl;

    const chips = $("share-host-chips");
    chips.innerHTML = "";
    const addChip = (label, origin, isGreen = false) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `net-chip${isGreen ? " tailscale" : ""}`;
      btn.textContent = label;
      btn.addEventListener("click", async () => {
        const nextUrl = buildShareUrlWithOrigin(origin, token);
        $("share-full-url").value = nextUrl;
        $("share-open-url-btn").href = nextUrl;
        await refreshShareQr(shareId, nextUrl);
      });
      chips.appendChild(btn);
    };

    if (state.tunnelStatus?.effectivePublicUrl) {
      addChip(`🌐 Public Internet: ${state.tunnelStatus.effectivePublicUrl}`, state.tunnelStatus.effectivePublicUrl, true);
    }
    if (state.netInfo?.tailscaleUrl) {
      addChip(`Tailscale: ${state.netInfo.tailscaleUrl}`, state.netInfo.tailscaleUrl, !state.tunnelStatus?.effectivePublicUrl);
    }
    for (const lan of state.netInfo?.lanUrls || []) {
      addChip(`LAN: ${lan}`, lan);
    }
    addChip(`Hiện tại: ${window.location.origin}`, window.location.origin);

    await refreshShareQr(shareId, initialUrl);
  }

  async function refreshShareQr(shareId, fullUrl) {
    try {
      const res = await apiFetch(`/api/shares/${shareId}/qr?url=${encodeURIComponent(fullUrl)}`);
      if (!res.ok) return;
      const data = await res.json();
      $("share-qr-img").src = data.qrDataUri;
      $("share-qr-box").classList.remove("hidden");
    } catch {
      $("share-qr-box").classList.add("hidden");
    }
  }

  async function loadSharesManager() {
    const res = await apiFetch("/api/shares");
    if (!res.ok) return;
    const data = await res.json();
    const shares = data.shares || [];
    const list = $("shares-list");
    list.innerHTML = "";
    $("shares-empty").classList.toggle("hidden", shares.length > 0);
    loadSharesBadge();

    const origin = getRecommendedShareOrigin();
    const typeMap = { media: "Tệp đơn", folder: "Thư mục", collection: "Bộ sưu tập" };

    shares.forEach((s) => {
      const expired = s.expiresAt && new Date(s.expiresAt).getTime() <= Date.now();
      const statusClass = !s.isActive ? "off" : expired ? "expired" : "active";
      const statusText = !s.isActive ? "Đã tắt" : expired ? "Hết hạn" : "Đang bật";
      const shareUrl = buildShareUrlWithOrigin(origin, s.token);

      const card = document.createElement("div");
      card.className = "share-item-card";
      card.innerHTML = `
        <div class="share-item-main">
          <div class="share-item-title-row">
            <strong>${escapeHtml(s.title)}</strong>
            <span class="type-badge">${typeMap[s.targetType] || s.targetType}</span>
            <span class="status-badge ${statusClass}">${statusText}</span>
            ${s.hasPassword ? '<span class="drive-badge">🔒 Có mật khẩu</span>' : ""}
            ${!s.allowDownload ? '<span class="drive-badge">🚫 Chỉ xem</span>' : ""}
          </div>
          <div class="share-item-stats">
            <span>Đối tượng: <strong>${escapeHtml(s.targetName)}</strong> (${s.itemCount} mục)</span>
            <span>👁 ${s.viewCount} lượt xem</span>
            <span>⬇ ${s.downloadCount} lượt tải</span>
            <span>${s.expiresAt ? `Hết hạn: ${formatDateTime(s.expiresAt)}` : "Vĩnh viễn"}</span>
          </div>
          <div><code>/s/${escapeHtml(s.token)}</code></div>
        </div>
        <div class="share-item-actions">
          <button class="btn btn-primary btn-sm copy-btn" type="button">Sao chép link</button>
          <a class="btn btn-soft btn-sm" href="/s/${escapeHtml(s.token)}" target="_blank" rel="noopener">Mở xem</a>
          <button class="btn btn-soft btn-sm edit-btn" type="button">Sửa / QR</button>
          <button class="btn btn-ghost btn-sm toggle-btn" type="button">${s.isActive ? "Tạm tắt" : "Bật lại"}</button>
          <button class="btn btn-danger btn-sm del-btn" type="button">Xóa</button>
        </div>
      `;

      card.querySelector(".copy-btn").addEventListener("click", async () => {
        await copyText(shareUrl);
        toast(`Đã sao chép: ${shareUrl}`, "ok");
      });
      card.querySelector(".edit-btn").addEventListener("click", () => {
        openShareModal({ mode: "edit", editShare: s, targetType: s.targetType, targetId: s.targetId });
      });
      card.querySelector(".toggle-btn").addEventListener("click", async () => {
        const r = await apiFetch(`/api/shares/${s.id}`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ isActive: !s.isActive }),
        });
        if (r.ok) {
          toast(s.isActive ? "Đã tạm tắt liên kết." : "Đã bật lại liên kết.", "ok");
          loadSharesManager();
        }
      });
      card.querySelector(".del-btn").addEventListener("click", async () => {
        const ok = await askConfirm("Xóa liên kết chia sẻ?", `Người có link "/s/${s.token}" sẽ không thể truy cập được nữa.`, "Xóa link");
        if (!ok) return;
        const r = await apiFetch(`/api/shares/${s.id}`, { method: "DELETE" });
        if (r.ok) {
          toast("Đã xóa liên kết chia sẻ.", "ok");
          loadSharesManager();
        }
      });

      list.appendChild(card);
    });
  }

  // ========== Lightbox ==========
  function openLightbox(index) {
    const list = currentLightboxList();
    if (index < 0 || index >= list.length) return;
    state.lbIndex = index;
    const item = list[index];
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
      img.addEventListener("click", () => img.classList.toggle("zoomed"));
      stage.appendChild(img);
    }

    $("lb-filename").textContent = item.fileName;
    const parts = [formatDateTime(item.takenAt), formatBytes(item.fileSize)];
    if (item.albumName) parts.push(item.albumName);
    if (item.deviceName) parts.push(item.deviceName);
    $("lb-info").textContent = parts.join(" • ");
    $("lb-download").href = `${fileUrl}?download=1`;

    const isTrash = state.view === "trash";
    $("lb-share").classList.toggle("hidden", isTrash);
    $("lb-folder").classList.toggle("hidden", isTrash);
    $("lb-fav").classList.toggle("hidden", isTrash);
    $("lb-fav").textContent = item.isFavorite ? "❤️ Đã thích" : "🤍 Yêu thích";
    $("lb-restore").classList.toggle("hidden", !isTrash);
    $("lb-delete").textContent = isTrash ? "Xóa vĩnh viễn" : "Xóa";
    $("lightbox").classList.remove("hidden");
  }

  function closeLightbox() {
    $("lb-stage").innerHTML = "";
    $("lightbox").classList.add("hidden");
    state.lbIndex = -1;
  }

  function navigateLightbox(delta) {
    const list = currentLightboxList();
    const next = state.lbIndex + delta;
    if (next >= 0 && next < list.length) openLightbox(next);
  }

  async function toggleCurrentFavorite() {
    const item = currentLightboxItem();
    if (!item) return;
    const nextFav = !item.isFavorite;
    const res = await apiFetch(`/api/media/${item.id}/favorite`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ isFavorite: nextFav }),
    });
    if (res.ok) {
      item.isFavorite = nextFav;
      $("lb-fav").textContent = nextFav ? "❤️ Đã thích" : "🤍 Yêu thích";
      loadStats();
      if (state.view === "drive") loadDriveFolder(state.currentFolderId);
      else loadGallery(true);
    }
  }

  async function restoreCurrentLightboxItem() {
    const item = currentLightboxItem();
    if (!item) return;
    const res = await apiFetch("/api/media/batch-restore", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ ids: [item.id] }),
    });
    if (res.ok) {
      closeLightbox();
      toast("Đã khôi phục mục.", "ok");
      await Promise.all([loadGallery(true), loadStats(), loadAlbums()]);
    }
  }

  async function deleteCurrentLightboxItem() {
    const item = currentLightboxItem();
    if (!item) return;
    const isTrash = state.view === "trash";
    const ok = await askConfirm(
      isTrash ? "Xóa vĩnh viễn?" : "Chuyển vào Thùng rác?",
      isTrash ? `Xóa VĨNH VIỄN "${item.fileName}" khỏi ổ cứng?` : `Chuyển "${item.fileName}" vào Thùng rác?`,
      isTrash ? "Xóa vĩnh viễn" : "Chuyển thùng rác"
    );
    if (!ok) return;

    const res = await apiFetch(`/api/media/${item.id}${isTrash ? "?permanent=1" : ""}`, { method: "DELETE" });
    if (res.ok) {
      closeLightbox();
      toast(isTrash ? "Đã xóa vĩnh viễn." : "Đã chuyển vào Thùng rác.", "ok");
      if (state.view === "drive") await loadDriveFolder(state.currentFolderId);
      else await loadGallery(true);
      await Promise.all([loadStats(), loadAlbums()]);
    }
  }

  // ========== Admin: Multi-Drive Pool, Network, Stats, Tokens ==========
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
      state.netInfo = info;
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

      $("storage-dot").className = `status-dot ${online ? "ok" : "off"}`;
      $("storage-pill-text").textContent = online ? "Ổ cứng: Online" : "Ổ cứng: Offline";

      $("stat-online").textContent = online ? "Online" : "Offline";
      $("stat-counts").textContent = `${s.totalPhotos} ảnh • ${s.totalVideos} video • ${s.totalFiles || 0} file`;
      $("stat-used").textContent = formatBytes(s.totalBytes);
      $("stat-ram").textContent = `${(s.workingSetBytes / (1024 * 1024)).toFixed(1)} MB`;

      const extraCount = Array.isArray(s.vaultPaths) && s.vaultPaths.length > 1 ? s.vaultPaths.length - 1 : 0;
      $("stat-vault-path").textContent = extraCount > 0
        ? `${s.vaultPath || "--"} (+${extraCount} ổ dự phòng)`
        : (s.vaultPath || "--");
      $("sidebar-pool-caption").textContent = extraCount > 0
        ? `${s.vaultPath || "--"} (+${extraCount} ổ tràn)`
        : (s.vaultPath || "--");

      const totalCount = (s.totalPhotos || 0) + (s.totalVideos || 0) + (s.totalFiles || 0);
      $("nav-badge-all").textContent = String(totalCount);
      $("nav-badge-all").classList.toggle("hidden", totalCount === 0);
      $("nav-badge-fav").textContent = String(s.favoriteCount || 0);
      $("nav-badge-fav").classList.toggle("hidden", !s.favoriteCount);
      $("nav-badge-trash").textContent = String(s.trashCount || 0);
      $("nav-badge-trash").classList.toggle("hidden", !s.trashCount);

      if (s.driveTotalBytes > 0) {
        const usedDrive = s.driveTotalBytes - s.driveFreeBytes;
        const pct = Math.min(100, Math.round((usedDrive / s.driveTotalBytes) * 100));
        $("disk-fill").style.width = `${pct}%`;
        $("sidebar-disk-fill").style.width = `${pct}%`;
        const freeText = `Trống ${formatBytes(s.driveFreeBytes)} / ${formatBytes(s.driveTotalBytes)}`;
        $("stat-drive-free").textContent = freeText;
        $("sidebar-disk-caption").textContent = freeText;
      }
    } catch {
      $("storage-dot").className = "status-dot off";
      $("storage-pill-text").textContent = "Ổ cứng: Offline";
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
          <button class="btn btn-danger btn-sm" type="button">Thu hồi</button>
        `;
        row.querySelector("button").addEventListener("click", async () => {
          const ok = await askConfirm("Thu hồi thiết bị?", `Thiết bị "${t.name}" sẽ không thể tự động đồng bộ được nữa.`, "Thu hồi");
          if (!ok) return;
          await apiFetch(`/api/admin/tokens/${t.id}`, { method: "DELETE" });
          loadTokens();
        });
        list.appendChild(row);
      }
    } catch {
      // ignore
    }
  }

  // ========== Browser Chunked Upload + SHA-256 ==========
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

  async function uploadFilesFromBrowser(files, targetFolderId = null) {
    const banner = $("upload-banner");
    const statusText = $("upload-status-text");
    const pctText = $("upload-pct-text");
    const fill = $("upload-progress-fill");
    banner.classList.remove("hidden");

    const uploadedMediaIds = [];

    for (let i = 0; i < files.length; i++) {
      const file = files[i];
      statusText.textContent = `(${i + 1}/${files.length}) Đang tính mã băm ${file.name}...`;
      pctText.textContent = "0%";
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
        if (!initRes.ok) {
          throw new Error(initData.error || "Không khởi tạo được upload");
        }
        if (initData.alreadyExists) {
          fill.style.width = "100%";
          pctText.textContent = "100%";
          if (initData.existingMediaId) uploadedMediaIds.push(initData.existingMediaId);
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
          pctText.textContent = `${pct}%`;
          statusText.textContent = `(${i + 1}/${files.length}) Đang tải ${file.name}`;
        }

        const compRes = await apiFetch(`/api/uploads/${initData.uploadId}/complete`, { method: "POST" });
        const compData = await compRes.json().catch(() => ({}));
        if (compData.media?.id) uploadedMediaIds.push(compData.media.id);
      } catch (err) {
        toast(`Lỗi tải ${file.name}: ${err.message}`, "err");
      }
    }

    if (targetFolderId && uploadedMediaIds.length > 0) {
      await apiFetch(`/api/folders/${targetFolderId}/items`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ mediaIds: uploadedMediaIds }),
      });
    }

    statusText.textContent = "Hoàn tất tải lên!";
    pctText.textContent = "100%";
    toast(`Đã tải lên ${files.length} tệp.`, "ok");
    setTimeout(() => banner.classList.add("hidden"), 1800);

    if (state.view === "drive") {
      await Promise.all([loadDriveFolder(state.currentFolderId), loadFolderBadge(), loadStats()]);
    } else {
      await Promise.all([loadGallery(true), loadAlbums(), loadStats()]);
    }
  }

  init();
})();

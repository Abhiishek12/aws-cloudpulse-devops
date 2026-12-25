const els = {
  globalPulse: document.getElementById("globalPulse"),
  slotBadge: document.getElementById("slotBadge"),
  hostBadge: document.getElementById("hostBadge"),
  cacheBadge: document.getElementById("cacheBadge"),
  topoApiLabel: document.getElementById("topoApiLabel"),
  apiStatus: document.getElementById("apiStatus"),
  apiMeta: document.getElementById("apiMeta"),
  pgStatus: document.getElementById("pgStatus"),
  pgMeta: document.getElementById("pgMeta"),
  redisStatus: document.getElementById("redisStatus"),
  redisMeta: document.getElementById("redisMeta"),
  serviceCount: document.getElementById("serviceCount"),
  healthyCount: document.getElementById("healthyCount"),
  servicesBody: document.getElementById("servicesBody"),
  serviceForm: document.getElementById("serviceForm"),
  formFeedback: document.getElementById("formFeedback"),
  refreshBtn: document.getElementById("refreshBtn"),
};

function escapeHtml(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#039;");
}

function setKpiState(el, text, stateClass) {
  el.textContent = text;
  el.classList.remove("ok", "warn", "err");
  if (stateClass) el.classList.add(stateClass);
}

async function fetchHealthAndReadiness() {
  try {
    const [healthRes, readyRes] = await Promise.all([
      fetch("/api/health"),
      fetch("/api/ready"),
    ]);

    const health = await healthRes.json();
    const ready = await readyRes.json();

    const slot = (health.color || "blue").toUpperCase();
    els.slotBadge.textContent = `SLOT: ${slot}`;
    els.slotBadge.classList.toggle("green-slot", slot === "GREEN");
    els.hostBadge.textContent = `HOST: ${health.hostname || "unknown"}`;
    els.topoApiLabel.textContent = `FastAPI (${slot.toLowerCase()})`;

    setKpiState(els.apiStatus, health.status || "ok", "ok");
    els.apiMeta.textContent = `v${health.version} • Uptime ${health.uptime_seconds}s`;

    const pg = ready.dependencies?.postgres || { status: "down" };
    const rd = ready.dependencies?.redis || { status: "down" };

    setKpiState(els.pgStatus, pg.status, pg.status === "up" ? "ok" : "err");
    els.pgMeta.textContent = pg.status === "up" ? `Latency: ${pg.latency_ms} ms` : "Connection error";

    setKpiState(els.redisStatus, rd.status, rd.status === "up" ? "ok" : "err");
    els.redisMeta.textContent = rd.status === "up" ? `Latency: ${rd.latency_ms} ms` : "Connection error";

    els.globalPulse.classList.toggle("degraded", ready.status !== "ready");
  } catch (err) {
    setKpiState(els.apiStatus, "DOWN", "err");
    els.apiMeta.textContent = "Unable to reach /api/health";
    els.globalPulse.classList.add("degraded");
  }
}

async function fetchServices() {
  try {
    const res = await fetch("/api/services");
    const cacheHeader = res.headers.get("X-Cache") || "MISS";
    els.cacheBadge.textContent = `CACHE: ${cacheHeader}`;

    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const data = await res.json();
    const services = data.services || [];

    els.serviceCount.textContent = String(services.length);
    const operational = services.filter((s) => s.status === "operational").length;
    els.healthyCount.textContent = `Operational: ${operational} / ${services.length}`;

    if (services.length === 0) {
      els.servicesBody.innerHTML =
        '<tr><td colspan="5" class="empty-row">No services registered yet.</td></tr>';
      return;
    }

    els.servicesBody.innerHTML = services
      .map(
        (svc) => `
      <tr>
        <td>
          <div class="svc-name">${escapeHtml(svc.name)}</div>
          <div class="svc-endpoint">${escapeHtml(svc.endpoint)}</div>
        </td>
        <td>${escapeHtml(svc.region)}</td>
        <td>${escapeHtml(svc.latency_ms)} ms</td>
        <td>
          <span class="status-badge status-${escapeHtml(svc.status)}">
            ${escapeHtml(svc.status)}
          </span>
        </td>
        <td>
          <div class="action-row">
            <button class="btn btn-secondary btn-xs" onclick="cycleStatus(${svc.id}, '${escapeHtml(svc.status)}')">
              Cycle
            </button>
            <button class="btn btn-danger btn-xs" onclick="removeService(${svc.id})">
              Delete
            </button>
          </div>
        </td>
      </tr>`
      )
      .join("");
  } catch (err) {
    els.servicesBody.innerHTML =
      '<tr><td colspan="5" class="empty-row">Failed to load services from API.</td></tr>';
  }
}

window.cycleStatus = async (id, current) => {
  const order = ["operational", "degraded", "maintenance", "outage"];
  const next = order[(order.indexOf(current) + 1) % order.length];
  await fetch(`/api/services/${id}`, {
    method: "PATCH",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ status: next }),
  });
  await refreshAll();
};

window.removeService = async (id) => {
  await fetch(`/api/services/${id}`, { method: "DELETE" });
  await refreshAll();
};

els.serviceForm.addEventListener("submit", async (e) => {
  e.preventDefault();
  const form = new FormData(els.serviceForm);
  const payload = {
    name: form.get("name"),
    endpoint: form.get("endpoint"),
    region: form.get("region"),
    latency_ms: Number(form.get("latency_ms")),
    status: form.get("status"),
  };

  els.formFeedback.classList.remove("error");
  els.formFeedback.textContent = "Submitting...";

  try {
    const res = await fetch("/api/services", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    });
    if (!res.ok) throw new Error("Could not register service");

    els.serviceForm.reset();
    els.formFeedback.textContent = "Service registered and Redis cache invalidated.";
    await refreshAll();
  } catch (err) {
    els.formFeedback.classList.add("error");
    els.formFeedback.textContent = err.message;
  }
});

async function refreshAll() {
  await Promise.all([fetchHealthAndReadiness(), fetchServices()]);
}

els.refreshBtn.addEventListener("click", refreshAll);

refreshAll();
setInterval(refreshAll, 15000);

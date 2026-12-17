import React, { useState } from 'react';
import {
  Key,
  Plus,
  Copy,
  Check,
  RefreshCw,
  Globe,
  ShieldCheck,
  Send,
  Trash2,
  PauseCircle,
  PlayCircle,
  Code2,
  Activity,
  X,
  AlertTriangle,
} from 'lucide-react';
import {
  useExternalApps,
  useGatewayStats,
  useCreateExternalApp,
  useUpdateExternalApp,
  useRotateExternalAppKey,
  useRotateWebhookSecret,
  useTestExternalWebhook,
  useDeleteExternalApp,
  ExternalAppItem,
} from '../hooks/useGateway';
import { Button } from '../components/ui/Button';
import { Badge } from '../components/ui/Badge';

export function OtpGatewayPage() {
  const { data: apps, isLoading: isLoadingApps } = useExternalApps();
  const { data: stats } = useGatewayStats();
  const createApp = useCreateExternalApp();
  const updateApp = useUpdateExternalApp();
  const rotateKey = useRotateExternalAppKey();
  const rotateSecret = useRotateWebhookSecret();
  const testWebhook = useTestExternalWebhook();
  const deleteApp = useDeleteExternalApp();

  const [isFormOpen, setIsFormOpen] = useState(false);
  const [editingApp, setEditingApp] = useState<ExternalAppItem | null>(null);
  const [formName, setFormName] = useState('');
  const [formDomain, setFormDomain] = useState('');
  const [formWebhookUrl, setFormWebhookUrl] = useState('');
  const [formAllowedIps, setFormAllowedIps] = useState('');
  const [formRateLimit, setFormRateLimit] = useState(60);
  const [formMaxPerUser5Min, setFormMaxPerUser5Min] = useState(3);
  const [formAllowUsername, setFormAllowUsername] = useState(true);
  const [formError, setFormError] = useState<string | null>(null);

  // One-time revealed credentials modal
  const [revealedCreds, setRevealedCreds] = useState<{
    title: string;
    appName: string;
    apiKey?: string;
    webhookSecret?: string;
  } | null>(null);
  const [copiedField, setCopiedField] = useState<string | null>(null);

  // Webhook test toast feedback
  const [webhookResult, setWebhookResult] = useState<{
    appName: string;
    delivered: boolean;
    statusCode?: number;
    latencyMs: number;
    error?: string;
  } | null>(null);

  const openCreateModal = () => {
    setEditingApp(null);
    setFormName('');
    setFormDomain('');
    setFormWebhookUrl('');
    setFormAllowedIps('');
    setFormRateLimit(60);
    setFormMaxPerUser5Min(3);
    setFormAllowUsername(true);
    setFormError(null);
    setIsFormOpen(true);
  };

  const openEditModal = (app: ExternalAppItem) => {
    setEditingApp(app);
    setFormName(app.name);
    setFormDomain(app.domain || '');
    setFormWebhookUrl(app.webhookUrl || '');
    setFormAllowedIps((app.allowedIps || []).join(', '));
    setFormRateLimit(app.rateLimitPerMin || 60);
    setFormMaxPerUser5Min(app.maxOtpPerUser5Min || 3);
    setFormAllowUsername(app.allowUsernameTarget);
    setFormError(null);
    setIsFormOpen(true);
  };

  const handleSaveForm = (e: React.FormEvent) => {
    e.preventDefault();
    setFormError(null);
    if (!formName.trim()) {
      setFormError('Nama aplikasi mitra wajib diisi.');
      return;
    }

    const allowedIps = formAllowedIps
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean);

    const payload = {
      name: formName.trim(),
      domain: formDomain.trim() || undefined,
      webhookUrl: formWebhookUrl.trim() || undefined,
      allowedIps,
      allowUsernameTarget: formAllowUsername,
      rateLimitPerMin: Number(formRateLimit) || 60,
      maxOtpPerUser5Min: Number(formMaxPerUser5Min) || 3,
    };

    if (editingApp) {
      updateApp.mutate(
        { appId: editingApp.id, data: payload },
        {
          onSuccess: () => setIsFormOpen(false),
          onError: (err: any) =>
            setFormError(err?.response?.data?.message || 'Gagal memperbarui aplikasi mitra.'),
        }
      );
    } else {
      createApp.mutate(payload, {
        onSuccess: (res) => {
          setIsFormOpen(false);
          setRevealedCreds({
            title: 'Kredensial Aplikasi Mitra Berhasil Dibuat',
            appName: res.app.name,
            apiKey: res.apiKey,
            webhookSecret: res.webhookSecret,
          });
        },
        onError: (err: any) =>
          setFormError(err?.response?.data?.message || 'Gagal membuat aplikasi mitra.'),
      });
    }
  };

  const handleCopy = async (field: string, value: string) => {
    try {
      await navigator.clipboard.writeText(value);
      setCopiedField(field);
      window.setTimeout(() => setCopiedField(null), 2000);
    } catch (_) {}
  };

  const handleRotateKey = (app: ExternalAppItem) => {
    if (!window.confirm(`Rotate API Key untuk "${app.name}"? API Key lama akan langsung nonaktif.`)) {
      return;
    }
    rotateKey.mutate(app.id, {
      onSuccess: (res) => {
        setRevealedCreds({
          title: 'API Key Baru Diterbitkan',
          appName: app.name,
          apiKey: res.apiKey,
        });
      },
    });
  };

  const handleRotateWebhookSecret = (app: ExternalAppItem) => {
    if (!window.confirm(`Rotate Webhook Secret untuk "${app.name}"?`)) return;
    rotateSecret.mutate(app.id, {
      onSuccess: (res) => {
        setRevealedCreds({
          title: 'Webhook Secret Baru Diterbitkan',
          appName: app.name,
          webhookSecret: res.webhookSecret,
        });
      },
    });
  };

  const handleTestWebhook = (app: ExternalAppItem) => {
    setWebhookResult(null);
    testWebhook.mutate(app.id, {
      onSuccess: (res) => {
        setWebhookResult({ appName: app.name, ...res });
      },
    });
  };

  const getStatusBadge = (status: string) => {
    switch (status) {
      case 'VERIFIED':
      case 'APPROVED':
      case 'ACTIVE':
        return <Badge variant="success">{status}</Badge>;
      case 'DELIVERED':
      case 'QUEUED':
        return <Badge variant="brand">{status}</Badge>;
      case 'EXPIRED':
      case 'SUSPENDED':
        return <Badge variant="warning">{status}</Badge>;
      default:
        return <Badge variant="error">{status}</Badge>;
    }
  };

  const ov = stats?.overview;

  return (
    <div className="space-y-6">
      {/* Header */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
        <div>
          <h1 className="text-xl font-extrabold tracking-tight text-neutral-900 flex items-center gap-2">
            <Key className="w-5 h-5 text-brand-600" />
            LAJU Verify — External OTP Gateway
          </h1>
          <p className="text-xs text-neutral-500 mt-1">
            Kelola aplikasi mitra eksternal untuk pengiriman OTP 6-digit, QR Pairing anonim, dan Interactive Push Approval.
          </p>
        </div>

        <Button
          variant="primary"
          icon={<Plus className="w-4 h-4" />}
          onClick={openCreateModal}
        >
          Daftarkan Aplikasi Mitra
        </Button>
      </div>

      {/* Overview Stats */}
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
        <div className="bg-white rounded-2xl border border-neutral-200/80 p-4 shadow-xs">
          <span className="text-[11px] font-bold uppercase tracking-wider text-neutral-400">
            Mitra Aktif
          </span>
          <div className="text-2xl font-black text-neutral-900 mt-1">
            {ov?.activeApps ?? 0}
            <span className="text-xs font-semibold text-neutral-400 ml-1">
              / {ov?.totalApps ?? 0}
            </span>
          </div>
        </div>
        <div className="bg-white rounded-2xl border border-neutral-200/80 p-4 shadow-xs">
          <span className="text-[11px] font-bold uppercase tracking-wider text-neutral-400">
            OTP & Challenge (24 Jam)
          </span>
          <div className="text-2xl font-black text-neutral-900 mt-1">
            {ov?.totalOtps24h ?? 0}
          </div>
        </div>
        <div className="bg-white rounded-2xl border border-neutral-200/80 p-4 shadow-xs">
          <span className="text-[11px] font-bold uppercase tracking-wider text-neutral-400">
            Terverifikasi / Disetujui (24 Jam)
          </span>
          <div className="text-2xl font-black text-emerald-600 mt-1">
            {ov?.verified24h ?? 0}
          </div>
        </div>
        <div className="bg-white rounded-2xl border border-neutral-200/80 p-4 shadow-xs">
          <span className="text-[11px] font-bold uppercase tracking-wider text-neutral-400">
            User Paired Aktif
          </span>
          <div className="text-2xl font-black text-neutral-900 mt-1">
            {ov?.totalLinks ?? 0}
          </div>
        </div>
      </div>

      {/* Webhook Test Result Banner */}
      {webhookResult && (
        <div
          className={`p-3.5 rounded-2xl border text-xs flex items-center justify-between gap-3 ${
            webhookResult.delivered
              ? 'bg-emerald-50 border-emerald-200 text-emerald-900'
              : 'bg-rose-50 border-rose-200 text-rose-900'
          }`}
        >
          <div>
            <strong>Test Webhook ({webhookResult.appName}):</strong>{' '}
            {webhookResult.delivered
              ? `Berhasil (HTTP ${webhookResult.statusCode}, ${webhookResult.latencyMs} ms)`
              : `Gagal — ${webhookResult.error || 'Tidak dapat dijangkau'} (${webhookResult.latencyMs} ms)`}
          </div>
          <button
            onClick={() => setWebhookResult(null)}
            className="text-neutral-500 hover:text-neutral-800"
          >
            <X className="w-4 h-4" />
          </button>
        </div>
      )}

      {/* Partner Apps Table */}
      <div className="bg-white rounded-2xl border border-neutral-200/80 shadow-xs overflow-hidden">
        <div className="px-5 py-3.5 border-b border-neutral-100 flex items-center justify-between">
          <h2 className="text-xs font-extrabold uppercase tracking-wider text-neutral-600 flex items-center gap-1.5">
            <ShieldCheck className="w-4 h-4 text-brand-600" />
            Daftar Aplikasi Mitra ({apps?.length ?? 0})
          </h2>
        </div>

        <div className="overflow-x-auto">
          <table className="w-full text-left text-xs">
            <thead className="bg-neutral-50/70 border-b border-neutral-100 text-neutral-500 uppercase tracking-wider text-[10px] font-bold">
              <tr>
                <th className="px-5 py-3">Aplikasi & Domain</th>
                <th className="px-5 py-3">API Key Prefix</th>
                <th className="px-5 py-3">Rate Limit</th>
                <th className="px-5 py-3">OTP 24j</th>
                <th className="px-5 py-3">Status</th>
                <th className="px-5 py-3 text-right">Aksi</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-neutral-100">
              {isLoadingApps ? (
                <tr>
                  <td colSpan={6} className="px-5 py-8 text-center text-neutral-400">
                    Memuat daftar aplikasi mitra...
                  </td>
                </tr>
              ) : apps && apps.length > 0 ? (
                apps.map((app) => (
                  <tr key={app.id} className="hover:bg-neutral-50/50">
                    <td className="px-5 py-3.5">
                      <div className="font-bold text-neutral-900">{app.name}</div>
                      <div className="text-[11px] text-neutral-500 flex items-center gap-1 mt-0.5">
                        <Globe className="w-3 h-3 text-neutral-400" />
                        {app.domain || 'Domain belum diatur'}
                        {app.allowUsernameTarget && (
                          <span className="ml-1.5 px-1.5 py-0.2 rounded bg-neutral-100 text-neutral-600 text-[10px]">
                            @username
                          </span>
                        )}
                      </div>
                      {app.webhookUrl && (
                        <div className="text-[10px] text-neutral-400 truncate max-w-xs mt-0.5 font-mono">
                          Webhook: {app.webhookUrl}
                        </div>
                      )}
                    </td>
                    <td className="px-5 py-3.5 font-mono text-[11px] text-neutral-600">
                      {app.apiKeyPrefix}••••
                    </td>
                    <td className="px-5 py-3.5 text-[11px] text-neutral-600">
                      <div>{app.rateLimitPerMin} req/mnt</div>
                      <div className="text-neutral-400">{app.maxOtpPerUser5Min}/user/5m</div>
                    </td>
                    <td className="px-5 py-3.5 font-bold text-neutral-900">
                      {app.otpCount24h}
                    </td>
                    <td className="px-5 py-3.5">{getStatusBadge(app.status)}</td>
                    <td className="px-5 py-3.5 text-right">
                      <div className="flex items-center justify-end gap-1.5 flex-wrap">
                        <Button
                          size="sm"
                          variant="outline"
                          onClick={() => openEditModal(app)}
                        >
                          Edit
                        </Button>
                        <Button
                          size="sm"
                          variant="outline"
                          icon={<RefreshCw className="w-3 h-3" />}
                          onClick={() => handleRotateKey(app)}
                          title="Rotate API Key"
                        >
                          Key
                        </Button>
                        {app.webhookUrl && (
                          <>
                            <Button
                              size="sm"
                              variant="outline"
                              icon={<Send className="w-3 h-3" />}
                              onClick={() => handleTestWebhook(app)}
                              title="Test Webhook"
                            >
                              Test WH
                            </Button>
                            <Button
                              size="sm"
                              variant="outline"
                              onClick={() => handleRotateWebhookSecret(app)}
                              title="Rotate Webhook Secret"
                            >
                              WH Sec
                            </Button>
                          </>
                        )}
                        <Button
                          size="sm"
                          variant="outline"
                          className={
                            app.status === 'ACTIVE'
                              ? 'text-amber-700 border-amber-200 hover:bg-amber-50'
                              : 'text-emerald-700 border-emerald-200 hover:bg-emerald-50'
                          }
                          icon={
                            app.status === 'ACTIVE' ? (
                              <PauseCircle className="w-3 h-3" />
                            ) : (
                              <PlayCircle className="w-3 h-3" />
                            )
                          }
                          onClick={() =>
                            updateApp.mutate({
                              appId: app.id,
                              data: { status: app.status === 'ACTIVE' ? 'SUSPENDED' : 'ACTIVE' },
                            })
                          }
                        >
                          {app.status === 'ACTIVE' ? 'Pause' : 'Aktifkan'}
                        </Button>
                        <Button
                          size="sm"
                          variant="outline"
                          className="text-rose-600 border-rose-200 hover:bg-rose-50"
                          icon={<Trash2 className="w-3 h-3" />}
                          onClick={() => {
                            if (window.confirm(`Hapus permanen aplikasi mitra "${app.name}"?`)) {
                              deleteApp.mutate(app.id);
                            }
                          }}
                        />
                      </div>
                    </td>
                  </tr>
                ))
              ) : (
                <tr>
                  <td colSpan={6} className="px-5 py-8 text-center text-neutral-400">
                    Belum ada aplikasi mitra terdaftar. Klik "Daftarkan Aplikasi Mitra" untuk mulai.
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      </div>

      {/* Quick Integration Guide */}
      <div className="bg-neutral-900 text-neutral-100 rounded-2xl p-5 space-y-3 shadow-xs">
        <div className="flex items-center gap-2 text-xs font-bold text-brand-400">
          <Code2 className="w-4 h-4" />
          Contoh Integrasi API Eksternal (LAJU Verify Gateway v1)
        </div>
        <pre className="text-[11px] font-mono overflow-x-auto bg-black/40 p-3.5 rounded-xl border border-white/10 leading-relaxed">
{`# 1. Kirim OTP 6-digit ke user LAJU
curl -X POST https://api.laju.chat/v1/gateway/otp/send \\
  -H "Authorization: Bearer laju_live_YOUR_API_KEY" \\
  -H "Content-Type: application/json" \\
  -d '{"recipient":"@username","purpose":"LOGIN","codeMode":"LAJU_GENERATED","ttlSeconds":300}'

# 2. Verifikasi kode OTP dari user
curl -X POST https://api.laju.chat/v1/gateway/otp/verify \\
  -H "Authorization: Bearer laju_live_YOUR_API_KEY" \\
  -H "Content-Type: application/json" \\
  -d '{"requestId":"otp_...","code":"482910"}'`}
        </pre>
      </div>

      {/* Recent Audit Logs */}
      <div className="bg-white rounded-2xl border border-neutral-200/80 shadow-xs overflow-hidden">
        <div className="px-5 py-3.5 border-b border-neutral-100">
          <h2 className="text-xs font-extrabold uppercase tracking-wider text-neutral-600 flex items-center gap-1.5">
            <Activity className="w-4 h-4 text-neutral-600" />
            Log Pengiriman OTP & Challenge Terbaru (Tanpa Plaintext OTP)
          </h2>
        </div>
        <div className="overflow-x-auto">
          <table className="w-full text-left text-xs">
            <thead className="bg-neutral-50/70 border-b border-neutral-100 text-neutral-500 uppercase tracking-wider text-[10px] font-bold">
              <tr>
                <th className="px-5 py-3">Request ID</th>
                <th className="px-5 py-3">Aplikasi</th>
                <th className="px-5 py-3">Penerima</th>
                <th className="px-5 py-3">Mode / Tujuan</th>
                <th className="px-5 py-3">Status</th>
                <th className="px-5 py-3">Waktu</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-neutral-100">
              {stats?.recentAudits && stats.recentAudits.length > 0 ? (
                stats.recentAudits.map((row) => (
                  <tr key={row.id} className="hover:bg-neutral-50/50">
                    <td className="px-5 py-2.5 font-mono text-[11px] text-neutral-500">
                      {row.requestId}
                    </td>
                    <td className="px-5 py-2.5 font-semibold text-neutral-900">
                      {row.appName}
                    </td>
                    <td className="px-5 py-2.5 text-neutral-700">@{row.username}</td>
                    <td className="px-5 py-2.5 text-[11px] text-neutral-600">
                      {row.mode} • {row.purpose}
                    </td>
                    <td className="px-5 py-2.5">{getStatusBadge(row.status)}</td>
                    <td className="px-5 py-2.5 text-[11px] text-neutral-500">
                      {new Date(row.createdAt).toLocaleString('id-ID')}
                    </td>
                  </tr>
                ))
              ) : (
                <tr>
                  <td colSpan={6} className="px-5 py-6 text-center text-neutral-400">
                    Belum ada aktivitas OTP Gateway.
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      </div>

      {/* Create / Edit Partner App Modal */}
      {isFormOpen && (
        <div className="fixed inset-0 z-50 bg-neutral-900/60 backdrop-blur-xs flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl border border-neutral-200 shadow-2xl max-w-lg w-full overflow-hidden">
            <div className="flex items-center justify-between px-6 py-4 border-b border-neutral-100 bg-neutral-50/60">
              <h3 className="text-sm font-extrabold text-neutral-900">
                {editingApp ? `Edit Mitra: ${editingApp.name}` : 'Daftarkan Aplikasi Mitra Baru'}
              </h3>
              <button
                onClick={() => setIsFormOpen(false)}
                className="w-8 h-8 rounded-full flex items-center justify-center text-neutral-400 hover:bg-neutral-100"
              >
                <X className="w-4 h-4" />
              </button>
            </div>
            <form onSubmit={handleSaveForm} className="p-6 space-y-4 text-xs">
              {formError && (
                <div className="p-3 rounded-xl bg-rose-50 border border-rose-200 text-rose-700 flex items-center gap-2">
                  <AlertTriangle className="w-4 h-4 flex-shrink-0" />
                  <span>{formError}</span>
                </div>
              )}

              <div>
                <label className="block font-bold text-neutral-700 mb-1">
                  Nama Resmi Aplikasi <span className="text-rose-500">*</span>
                </label>
                <input
                  type="text"
                  value={formName}
                  onChange={(e) => setFormName(e.target.value)}
                  placeholder="Contoh: TokoABC / ERP Internal"
                  className="w-full px-3.5 py-2 rounded-xl border border-neutral-200 focus:outline-none focus:border-neutral-900"
                  required
                />
              </div>

              <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                <div>
                  <label className="block font-bold text-neutral-700 mb-1">Domain Resmi</label>
                  <input
                    type="text"
                    value={formDomain}
                    onChange={(e) => setFormDomain(e.target.value)}
                    placeholder="app.tokoabc.com"
                    className="w-full px-3.5 py-2 rounded-xl border border-neutral-200 focus:outline-none focus:border-neutral-900"
                  />
                </div>
                <div>
                  <label className="block font-bold text-neutral-700 mb-1">Webhook URL (Opsional)</label>
                  <input
                    type="url"
                    value={formWebhookUrl}
                    onChange={(e) => setFormWebhookUrl(e.target.value)}
                    placeholder="https://api.tokoabc.com/laju-webhook"
                    className="w-full px-3.5 py-2 rounded-xl border border-neutral-200 focus:outline-none focus:border-neutral-900"
                  />
                </div>
              </div>

              <div>
                <label className="block font-bold text-neutral-700 mb-1">
                  IP Allowlist (pisahkan koma, kosongkan = semua IP)
                </label>
                <input
                  type="text"
                  value={formAllowedIps}
                  onChange={(e) => setFormAllowedIps(e.target.value)}
                  placeholder="103.10.20.30, 34.101.12.5"
                  className="w-full px-3.5 py-2 rounded-xl border border-neutral-200 focus:outline-none focus:border-neutral-900 font-mono"
                />
              </div>

              <div className="grid grid-cols-2 gap-3">
                <div>
                  <label className="block font-bold text-neutral-700 mb-1">Rate Limit / Menit</label>
                  <input
                    type="number"
                    min={5}
                    max={5000}
                    value={formRateLimit}
                    onChange={(e) => setFormRateLimit(Number(e.target.value))}
                    className="w-full px-3.5 py-2 rounded-xl border border-neutral-200 focus:outline-none focus:border-neutral-900"
                  />
                </div>
                <div>
                  <label className="block font-bold text-neutral-700 mb-1">Maks OTP / User / 5m</label>
                  <input
                    type="number"
                    min={1}
                    max={20}
                    value={formMaxPerUser5Min}
                    onChange={(e) => setFormMaxPerUser5Min(Number(e.target.value))}
                    className="w-full px-3.5 py-2 rounded-xl border border-neutral-200 focus:outline-none focus:border-neutral-900"
                  />
                </div>
              </div>

              <label className="flex items-center gap-2 pt-1 cursor-pointer select-none">
                <input
                  type="checkbox"
                  checked={formAllowUsername}
                  onChange={(e) => setFormAllowUsername(e.target.checked)}
                  className="rounded border-neutral-300"
                />
                <span className="text-neutral-700 font-medium">
                  Izinkan pengiriman langsung via <code>@username</code> (selain Link Token QR)
                </span>
              </label>

              <div className="flex justify-end gap-2 pt-2">
                <Button type="button" variant="outline" onClick={() => setIsFormOpen(false)}>
                  Batal
                </Button>
                <Button
                  type="submit"
                  variant="primary"
                  disabled={createApp.isPending || updateApp.isPending}
                >
                  {editingApp ? 'Simpan Perubahan' : 'Buat & Terbitkan API Key'}
                </Button>
              </div>
            </form>
          </div>
        </div>
      )}

      {/* One-Time Secret Reveal Modal */}
      {revealedCreds && (
        <div className="fixed inset-0 z-[60] bg-neutral-900/60 backdrop-blur-xs flex items-center justify-center p-4">
          <div className="bg-white rounded-3xl border border-neutral-200 shadow-2xl max-w-lg w-full overflow-hidden">
            <div className="px-6 py-4 border-b border-neutral-100 bg-emerald-50/70">
              <h3 className="text-sm font-extrabold text-emerald-900">{revealedCreds.title}</h3>
              <p className="text-xs text-emerald-700 mt-0.5">
                Mitra: <strong>{revealedCreds.appName}</strong> — Simpan sekarang! Nilai asli hanya ditampilkan <strong>SATU KALI</strong>.
              </p>
            </div>
            <div className="p-6 space-y-4 text-xs">
              {revealedCreds.apiKey && (
                <div>
                  <label className="block font-bold text-neutral-600 mb-1">API Key (Bearer Token)</label>
                  <div className="flex items-center gap-2 p-2.5 rounded-xl bg-neutral-100 border border-neutral-200">
                    <code className="flex-1 break-all font-mono text-[11px] text-neutral-900 select-all">
                      {revealedCreds.apiKey}
                    </code>
                    <Button
                      size="sm"
                      variant="outline"
                      icon={copiedField === 'apiKey' ? <Check className="w-3.5 h-3.5" /> : <Copy className="w-3.5 h-3.5" />}
                      onClick={() => handleCopy('apiKey', revealedCreds.apiKey!)}
                    >
                      {copiedField === 'apiKey' ? 'Tersalin' : 'Salin'}
                    </Button>
                  </div>
                </div>
              )}

              {revealedCreds.webhookSecret && (
                <div>
                  <label className="block font-bold text-neutral-600 mb-1">Webhook HMAC Secret</label>
                  <div className="flex items-center gap-2 p-2.5 rounded-xl bg-neutral-100 border border-neutral-200">
                    <code className="flex-1 break-all font-mono text-[11px] text-neutral-900 select-all">
                      {revealedCreds.webhookSecret}
                    </code>
                    <Button
                      size="sm"
                      variant="outline"
                      icon={copiedField === 'whsec' ? <Check className="w-3.5 h-3.5" /> : <Copy className="w-3.5 h-3.5" />}
                      onClick={() => handleCopy('whsec', revealedCreds.webhookSecret!)}
                    >
                      {copiedField === 'whsec' ? 'Tersalin' : 'Salin'}
                    </Button>
                  </div>
                </div>
              )}

              <div className="flex justify-end pt-2">
                <Button variant="primary" onClick={() => setRevealedCreds(null)}>
                  Sudah Disimpan & Tutup
                </Button>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

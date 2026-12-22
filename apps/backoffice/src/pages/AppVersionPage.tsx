import { useState, useEffect } from 'react';
import { useForm } from 'react-hook-form';
import { zodResolver } from '@hookform/resolvers/zod';
import { z } from 'zod';
import {
  CheckCircle,
  AlertCircle,
  Smartphone,
  ShieldAlert,
  Save,
  Globe,
  FileText,
} from 'lucide-react';
import { useAppConfig, useUpdateAppConfig } from '../hooks/useAppConfig';
import { Button } from '../components/ui/Button';
import { Input } from '../components/ui/Input';
import { Badge } from '../components/ui/Badge';

const appConfigSchema = z.object({
  minAndroidVersion: z.string().min(1, 'Minimum Android version cannot be empty'),
  latestAndroidVersion: z.string().min(1, 'Latest Android version cannot be empty'),
  minIosVersion: z.string().optional(),
  latestIosVersion: z.string().optional(),
  playStoreUrl: z.string().optional(),
  appStoreUrl: z.string().optional(),
  releaseNotes: z.string().optional(),
  forceUpdate: z.boolean().default(false),
  maintenanceMode: z.boolean().default(false),
  maintenanceMessage: z.string().optional(),
});

type AppConfigFormValues = z.infer<typeof appConfigSchema>;

export function AppVersionPage() {
  const { data: config, isLoading } = useAppConfig();
  const updateConfig = useUpdateAppConfig();

  const [successMessage, setSuccessMessage] = useState<string | null>(null);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);

  const {
    register,
    handleSubmit,
    reset,
    formState: { errors },
  } = useForm<AppConfigFormValues>({
    resolver: zodResolver(appConfigSchema),
    defaultValues: {
      minAndroidVersion: '1.0.0',
      latestAndroidVersion: '1.0.0',
      minIosVersion: '1.0.0',
      latestIosVersion: '1.0.0',
      playStoreUrl: '',
      appStoreUrl: '',
      releaseNotes: '',
      forceUpdate: false,
      maintenanceMode: false,
      maintenanceMessage: '',
    },
  });

  useEffect(() => {
    if (config) {
      reset({
        minAndroidVersion: config.minAndroidVersion || '1.0.0',
        latestAndroidVersion: config.latestAndroidVersion || '1.0.0',
        minIosVersion: config.minIosVersion || config.minAndroidVersion || '1.0.0',
        latestIosVersion: config.latestIosVersion || config.latestAndroidVersion || '1.0.0',
        playStoreUrl: config.playStoreUrl || '',
        appStoreUrl: config.appStoreUrl || '',
        releaseNotes: config.releaseNotes || '',
        forceUpdate: config.forceUpdate || false,
        maintenanceMode: config.maintenanceMode || false,
        maintenanceMessage: config.maintenanceMessage || '',
      });
    }
  }, [config, reset]);

  const onSubmit = async (data: AppConfigFormValues) => {
    try {
      setErrorMessage(null);
      setSuccessMessage(null);
      await updateConfig.mutateAsync(data);
      setSuccessMessage('Store settings, release notes, and version policies saved successfully');
      setTimeout(() => setSuccessMessage(null), 4000);
    } catch (err: any) {
      setErrorMessage(
        err.response?.data?.message || 'Failed to save application configuration'
      );
    }
  };

  return (
    <div className="space-y-6 max-w-4xl">
      {/* Header */}
      <div>
        <h1 className="text-xl font-extrabold tracking-tight text-neutral-900">
          App Versioning & Store Distribution
        </h1>
        <p className="text-xs text-neutral-500 mt-1">
          Configure official Google Play Store and Apple App Store redirection URLs, manage client minimum/latest versions, and enforce maintenance windows.
        </p>
      </div>

      {successMessage && (
        <div className="p-3.5 rounded-2xl bg-emerald-50 border border-emerald-200/80 text-emerald-800 text-xs flex items-center gap-2.5 shadow-xs">
          <CheckCircle className="w-4 h-4 text-emerald-600 flex-shrink-0" />
          <span className="font-semibold">{successMessage}</span>
        </div>
      )}

      {errorMessage && (
        <div className="p-3.5 rounded-2xl bg-rose-50 border border-rose-200/80 text-rose-800 text-xs flex items-center gap-2.5 shadow-xs">
          <AlertCircle className="w-4 h-4 text-rose-600 flex-shrink-0" />
          <span className="font-semibold">{errorMessage}</span>
        </div>
      )}

      {/* SECTION 1: OFFICIAL STORE REDIRECTION & VERSION POLICIES */}
      {isLoading ? (
        <div className="bg-white rounded-2xl border border-neutral-200/80 p-8 text-center text-xs text-neutral-400">
          Loading system configuration...
        </div>
      ) : (
        <form onSubmit={handleSubmit(onSubmit)} className="space-y-6">
          {/* Card: Official Store URLs */}
          <div className="bg-white rounded-2xl border border-neutral-200/80 shadow-xs p-6 space-y-5">
            <div className="flex items-center gap-2.5 border-b border-neutral-100 pb-3">
              <Globe className="w-4 h-4 text-brand-600" />
              <h2 className="text-xs font-bold text-neutral-900 uppercase tracking-wider">
                Official App Store Redirection Links
              </h2>
            </div>

            <p className="text-xs text-neutral-500">
              When an update is detected, mobile clients will display an update reminder with a direct button that redirects users to these store URLs. If left empty, default store package identifiers will be used.
            </p>

            <div className="space-y-4">
              <div>
                <label className="block text-[11px] font-bold text-neutral-700 mb-1 uppercase tracking-wider">
                  Google Play Store URL / Intent
                </label>
                <Input
                  {...register('playStoreUrl')}
                  placeholder="market://details?id=com.laju.mobile (Default)"
                />
                <p className="text-[10px] text-neutral-400 mt-1">
                  Default: <code className="bg-neutral-100 px-1 py-0.5 rounded text-neutral-600">market://details?id=com.laju.mobile</code> (opens Google Play app directly, falls back to web)
                </p>
              </div>

              <div>
                <label className="block text-[11px] font-bold text-neutral-700 mb-1 uppercase tracking-wider">
                  Apple App Store URL
                </label>
                <Input
                  {...register('appStoreUrl')}
                  placeholder="https://apps.apple.com/app/laju/id... (Default)"
                />
                <p className="text-[10px] text-neutral-400 mt-1">
                  iOS client will redirect users directly to this Apple App Store link.
                </p>
              </div>
            </div>
          </div>

          {/* Card: Version Policy & Enforcement */}
          <div className="bg-white rounded-2xl border border-neutral-200/80 shadow-xs p-6 space-y-5">
            <div className="flex items-center gap-2.5 border-b border-neutral-100 pb-3">
              <Smartphone className="w-4 h-4 text-brand-600" />
              <h2 className="text-xs font-bold text-neutral-900 uppercase tracking-wider">
                Version Enforcement Policy
              </h2>
            </div>

            {/* Android Version Controls */}
            <div>
              <h3 className="text-xs font-bold text-neutral-800 mb-2">Android Version Targets</h3>
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <div>
                  <label className="block text-[11px] font-bold text-neutral-700 mb-1 uppercase tracking-wider">
                    Latest Android Version
                  </label>
                  <Input
                    {...register('latestAndroidVersion')}
                    placeholder="e.g. 1.0.12"
                  />
                  {errors.latestAndroidVersion && (
                    <p className="text-[10px] text-rose-500 mt-1">{errors.latestAndroidVersion.message}</p>
                  )}
                  <p className="text-[10px] text-neutral-400 mt-1">
                    Users on older versions will see the update reminder prompt
                  </p>
                </div>

                <div>
                  <label className="block text-[11px] font-bold text-neutral-700 mb-1 uppercase tracking-wider">
                    Minimum Supported Android Version
                  </label>
                  <Input
                    {...register('minAndroidVersion')}
                    placeholder="e.g. 1.0.0"
                  />
                  {errors.minAndroidVersion && (
                    <p className="text-[10px] text-rose-500 mt-1">{errors.minAndroidVersion.message}</p>
                  )}
                  <p className="text-[10px] text-neutral-400 mt-1">
                    Clients below this version will be blocked by Mandatory Force Update
                  </p>
                </div>
              </div>
            </div>

            {/* iOS Version Controls */}
            <div className="pt-2 border-t border-neutral-100">
              <h3 className="text-xs font-bold text-neutral-800 mb-2">iOS Version Targets</h3>
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                <div>
                  <label className="block text-[11px] font-bold text-neutral-700 mb-1 uppercase tracking-wider">
                    Latest iOS Version
                  </label>
                  <Input
                    {...register('latestIosVersion')}
                    placeholder="e.g. 1.0.12"
                  />
                  <p className="text-[10px] text-neutral-400 mt-1">
                    Target iOS release version currently offered to users
                  </p>
                </div>

                <div>
                  <label className="block text-[11px] font-bold text-neutral-700 mb-1 uppercase tracking-wider">
                    Minimum Supported iOS Version
                  </label>
                  <Input
                    {...register('minIosVersion')}
                    placeholder="e.g. 1.0.0"
                  />
                  <p className="text-[10px] text-neutral-400 mt-1">
                    iOS clients below this version will be blocked by Mandatory Force Update
                  </p>
                </div>
              </div>
            </div>

            <div className="pt-2 border-t border-neutral-100">
              <label className="flex items-start gap-3 p-3 rounded-xl bg-neutral-50/70 border border-neutral-200/60 cursor-pointer hover:bg-neutral-50 transition-colors">
                <input
                  type="checkbox"
                  {...register('forceUpdate')}
                  className="rounded border-neutral-300 text-neutral-900 focus:ring-neutral-900 h-4 w-4 mt-0.5"
                />
                <div>
                  <p className="text-xs font-bold text-neutral-900">
                    Enforce Mandatory Update (Force Update for all older builds)
                  </p>
                  <p className="text-[11px] text-neutral-500 mt-0.5">
                    When active, users running any version lower than the Latest Version will not have the "Later" option and must update via the store to proceed.
                  </p>
                </div>
              </label>
            </div>
          </div>

          {/* Card: Store Release Notes */}
          <div className="bg-white rounded-2xl border border-neutral-200/80 shadow-xs p-6 space-y-4">
            <div className="flex items-center gap-2.5 border-b border-neutral-100 pb-3">
              <FileText className="w-4 h-4 text-brand-600" />
              <h2 className="text-xs font-bold text-neutral-900 uppercase tracking-wider">
                Store Release Notes (Update Popup)
              </h2>
            </div>

            <div>
              <label className="block text-[11px] font-bold text-neutral-700 mb-1.5 uppercase tracking-wider">
                What&apos;s New / Release Notes
              </label>
              <textarea
                {...register('releaseNotes')}
                rows={5}
                placeholder={"e.g. Laju v1.0.16:\n• Lebih hemat baterai & kuota\n• Tampilan baru kartu grup (Patungan, Voting, Todo, Acara)\n• Perbaikan performa & stabilitas"}
                className="w-full text-xs rounded-xl border border-neutral-200 px-3 py-2.5 text-neutral-900 placeholder:text-neutral-400 focus:outline-none focus:ring-2 focus:ring-neutral-900/10 focus:border-neutral-900 transition-all resize-y"
              />
              <p className="text-[10px] text-neutral-400 mt-1.5">
                Displayed directly inside the mobile Google Play / App Store update prompt. Leave empty to hide the release notes box.
              </p>
            </div>
          </div>

          {/* Card: Maintenance Mode */}
          <div className="bg-white rounded-2xl border border-neutral-200/80 shadow-xs p-6 space-y-5">
            <div className="flex items-center gap-2.5 border-b border-neutral-100 pb-3">
              <ShieldAlert className="w-4 h-4 text-neutral-700" />
              <h2 className="text-xs font-bold text-neutral-900 uppercase tracking-wider">
                System Maintenance Mode
              </h2>
            </div>

            <div>
              <label className="flex items-start gap-3 p-3 rounded-xl bg-neutral-50/70 border border-neutral-200/60 cursor-pointer hover:bg-neutral-50 transition-colors">
                <input
                  type="checkbox"
                  {...register('maintenanceMode')}
                  className="rounded border-neutral-300 text-neutral-900 focus:ring-neutral-900 h-4 w-4 mt-0.5"
                />
                <div>
                  <div className="flex items-center gap-2">
                    <p className="text-xs font-bold text-neutral-900">
                      Enable Maintenance Mode
                    </p>
                    <Badge variant="warning">Restricted Access</Badge>
                  </div>
                  <p className="text-[11px] text-neutral-500 mt-0.5">
                    When active, new mobile requests will be temporarily suspended with the maintenance notice below.
                  </p>
                </div>
              </label>
            </div>

            <div>
              <label className="block text-[11px] font-bold text-neutral-700 mb-1.5 uppercase tracking-wider">
                User Maintenance Message
              </label>
              <textarea
                {...register('maintenanceMessage')}
                rows={3}
                placeholder="e.g. System is undergoing scheduled maintenance for performance upgrades. Please check back shortly."
                className="w-full text-xs rounded-xl border border-neutral-200 px-3 py-2 text-neutral-900 placeholder:text-neutral-400 focus:outline-none focus:ring-2 focus:ring-neutral-900/10 focus:border-neutral-900 transition-all resize-none"
              />
            </div>

            <div className="flex justify-end pt-2">
              <Button
                type="submit"
                variant="primary"
                icon={<Save className="w-4 h-4" />}
                isLoading={updateConfig.isPending}
              >
                Save Store Settings &amp; Release Notes
              </Button>
            </div>
          </div>
        </form>
      )}
    </div>
  );
}

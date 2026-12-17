import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { apiClient } from '../api/client';

export interface ExternalAppItem {
  id: string;
  name: string;
  slug: string;
  domain?: string | null;
  logoUrl?: string | null;
  apiKeyPrefix: string;
  webhookUrl?: string | null;
  allowedIps: string[];
  allowUsernameTarget: boolean;
  rateLimitPerMin: number;
  maxOtpPerUser5Min: number;
  status: 'ACTIVE' | 'SUSPENDED' | 'REVOKED';
  otpCount24h: number;
  createdAt: string;
  updatedAt: string;
  _count: {
    links: number;
    otpAudits: number;
  };
}

export interface GatewayStatsResponse {
  overview: {
    totalApps: number;
    activeApps: number;
    totalLinks: number;
    totalOtps24h: number;
    verified24h: number;
    delivered24h: number;
    expired24h: number;
    rejected24h: number;
  };
  recentAudits: {
    id: string;
    requestId: string;
    appName: string;
    appDomain?: string | null;
    username: string;
    mode: 'OTP_CODE' | 'PUSH_APPROVAL';
    purpose: string;
    status: string;
    clientIp?: string | null;
    expiresAt: string;
    deliveredAt?: string | null;
    completedAt?: string | null;
    createdAt: string;
  }[];
}

export function useGatewayStats() {
  return useQuery({
    queryKey: ['admin', 'gateway', 'stats'],
    queryFn: async (): Promise<GatewayStatsResponse> => {
      const res = await apiClient.get('/admin/gateway/stats');
      return res.data;
    },
  });
}

export function useExternalApps() {
  return useQuery({
    queryKey: ['admin', 'gateway', 'apps'],
    queryFn: async (): Promise<ExternalAppItem[]> => {
      const res = await apiClient.get('/admin/gateway/apps');
      return res.data;
    },
  });
}

export function useCreateExternalApp() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (payload: {
      name: string;
      domain?: string;
      logoUrl?: string;
      webhookUrl?: string;
      allowedIps?: string[];
      allowUsernameTarget?: boolean;
      rateLimitPerMin?: number;
      maxOtpPerUser5Min?: number;
    }) => {
      const res = await apiClient.post('/admin/gateway/apps', payload);
      return res.data as { app: ExternalAppItem; apiKey: string; webhookSecret: string };
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['admin', 'gateway'] });
    },
  });
}

export function useUpdateExternalApp() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (args: {
      appId: string;
      data: Partial<{
        name: string;
        domain: string;
        logoUrl: string;
        webhookUrl: string;
        allowedIps: string[];
        allowUsernameTarget: boolean;
        rateLimitPerMin: number;
        maxOtpPerUser5Min: number;
        status: 'ACTIVE' | 'SUSPENDED' | 'REVOKED';
      }>;
    }) => {
      const res = await apiClient.patch(`/admin/gateway/apps/${args.appId}`, args.data);
      return res.data;
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['admin', 'gateway'] });
    },
  });
}

export function useRotateExternalAppKey() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (appId: string) => {
      const res = await apiClient.post(`/admin/gateway/apps/${appId}/rotate-key`);
      return res.data as { success: boolean; appId: string; apiKeyPrefix: string; apiKey: string };
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['admin', 'gateway'] });
    },
  });
}

export function useRotateWebhookSecret() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (appId: string) => {
      const res = await apiClient.post(`/admin/gateway/apps/${appId}/rotate-webhook-secret`);
      return res.data as { success: boolean; appId: string; webhookSecret: string };
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['admin', 'gateway'] });
    },
  });
}

export function useTestExternalWebhook() {
  return useMutation({
    mutationFn: async (appId: string) => {
      const res = await apiClient.post(`/admin/gateway/apps/${appId}/test-webhook`);
      return res.data as {
        delivered: boolean;
        statusCode?: number;
        latencyMs: number;
        error?: string;
      };
    },
  });
}

export function useDeleteExternalApp() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: async (appId: string) => {
      const res = await apiClient.delete(`/admin/gateway/apps/${appId}`);
      return res.data;
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['admin', 'gateway'] });
    },
  });
}

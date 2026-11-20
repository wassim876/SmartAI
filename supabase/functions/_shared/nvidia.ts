// Shared NVIDIA NIM config + Supabase client helpers.
import { createClient, SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2';

export const NVIDIA_API_KEY = Deno.env.get('NVIDIA_API_KEY') ?? '';
export const NIM_BASE =
  Deno.env.get('NIM_BASE_URL') ?? 'https://integrate.api.nvidia.com/v1';

export interface ChatModel {
  /** NVIDIA NIM model id, sent verbatim as `model` in the completions call. */
  id: string;
  /** Human label for the in-app picker. */
  label: string;
  /** Can accept image_url content parts (i.e. usable for the vision path). */
  vision: boolean;
}

// The models the client is allowed to pick from. The client sends a `model`
// id; anything not on this list is rejected with 400 rather than forwarded to
// NVIDIA, so a caller can't bill arbitrary (or huge) models to our key.
//
// NVIDIA retires models regularly. The public catalog does not guarantee that
// a model is enabled for this account, so probe candidates with a real request
// before changing the deployed model.
export const CHAT_MODELS: ChatModel[] = [
  {
    id: 'nvidia/nemotron-3.5-lightning-30b-a3b',
    label: 'Nemotron 3.5 Lightning',
    vision: false,
  },
  {
    id: 'nvidia/nemotron-3-super-120b-a12b',
    label: 'Nemotron 3 Super',
    vision: false,
  },
  {
    id: 'openai/gpt-oss-20b',
    label: 'GPT-OSS 20B',
    vision: false,
  },
  {
    id: 'nvidia/nemotron-3.5-super-vl-120b-a12b',
    label: 'Nemotron 3.5 Super VL',
    vision: true,
  },
];

/// Used when the caller doesn't pick a model. Env-overridable so a retirement
/// can be worked around without a redeploy.
///
/// The Nemotron models are reasoning-capable: with a tight `max_tokens` they
/// can get cut off mid-chain-of-thought and return raw "thinking" text. At the
/// 1024-token default below they answer cleanly — don't lower that much.
export const DEFAULT_CHAT_MODEL =
  Deno.env.get('NIM_CHAT_MODEL') ?? 'nvidia/nemotron-3.5-lightning-30b-a3b';

/// Used whenever the request carries an image, regardless of the picked model.
export const DEFAULT_VISION_MODEL =
  Deno.env.get('NIM_VISION_MODEL') ??
  'nvidia/nemotron-3.5-super-vl-120b-a12b';

/// Resolves the model to call.
///
/// Returns `null` when [requested] is set but not allowlisted — callers should
/// turn that into a 400. A requested text-only model combined with an image
/// silently falls back to [DEFAULT_VISION_MODEL] (the response reports which
/// model actually ran, so the UI can show it).
export function resolveChatModel(
  requested: string | undefined,
  wantsVision: boolean,
): ChatModel | null {
  if (requested) {
    const picked = CHAT_MODELS.find((m) => m.id === requested);
    if (!picked) return null;
    if (!wantsVision || picked.vision) return picked;
    // Picked model can't see images — fall through to the vision default.
  }

  const fallbackId = wantsVision ? DEFAULT_VISION_MODEL : DEFAULT_CHAT_MODEL;
  return (
    CHAT_MODELS.find((m) => m.id === fallbackId) ??
      // An env override may name a model that isn't on the list; honour it.
      { id: fallbackId, label: fallbackId, vision: wantsVision }
  );
}

/// A Supabase client scoped to the CALLER's JWT, so RLS + auth.uid() apply
/// (needed for the quota RPC and admin checks).
export function userClient(authHeader: string): SupabaseClient {
  return createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_ANON_KEY')!,
    { global: { headers: { Authorization: authHeader } }, auth: { persistSession: false } },
  );
}

/// A service-role client that bypasses RLS — use ONLY after verifying the
/// caller is authorized (e.g. an admin).
export function adminClient(): SupabaseClient {
  return createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    { auth: { persistSession: false } },
  );
}

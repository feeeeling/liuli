import {
  createAgentSession,
  DefaultResourceLoader,
  getAgentDir,
  ModelRuntime,
  SessionManager,
  SettingsManager,
  type AgentSession,
  type AgentSessionEvent,
} from "@earendil-works/pi-coding-agent";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { randomUUID } from "node:crypto";
import { LiveModelCatalog } from "./model-catalog.ts";
import { buildContinuePrompt, buildUserPrompt, SYSTEM_PROMPT } from "./prompts.ts";
import { createWikiTools } from "./wiki.ts";
import type {
  AuthKind,
  HealthResponse,
  LoginPromptPayload,
  ModelsResponse,
  ProviderInfo,
  TaskRequest,
} from "./types.ts";

export interface RunHandlers {
  onDelta: (text: string) => void;
}

export interface LoginHandlers {
  onEvent: (event: AuthEvent) => void;
  onPrompt: (prompt: LoginPromptPayload) => void;
}

type RuntimeModel = Awaited<ReturnType<ModelRuntime["getAvailable"]>>[number];
type AuthEvent = {
  type: string;
  url?: string;
  instructions?: string;
  message?: string;
  userCode?: string;
  verificationUri?: string;
  links?: readonly { url: string; label?: string }[];
};
type AuthPrompt = Parameters<Parameters<ModelRuntime["login"]>[2]["prompt"]>[0];

const HOME_DIR = path.join(os.homedir(), ".liuli");

function ensureHome(): string {
  fs.mkdirSync(HOME_DIR, { recursive: true });
  return HOME_DIR;
}

function modelKey(model: RuntimeModel): string {
  return `${model.provider}/${model.id}`;
}

function isVision(model: RuntimeModel): boolean {
  return model.input.includes("image");
}

function pickModel(
  available: readonly RuntimeModel[],
  prefer: string | undefined,
  preferVision: boolean,
): RuntimeModel | undefined {
  if (available.length === 0) return undefined;
  if (prefer) {
    const found = available.find(
      (m) =>
        m.id === prefer ||
        modelKey(m) === prefer ||
        m.name === prefer,
    );
    if (found) return found;
  }
  const env = process.env.LIULI_MODEL?.trim();
  if (env) {
    const found = available.find(
      (m) => m.id === env || modelKey(m) === env || m.name === env,
    );
    if (found) return found;
  }
  const pool = preferVision
    ? available.filter((m) => isVision(m))
    : available;
  const search = pool.length > 0 ? pool : available;
  const preferred = [
    "grok-4.6",
    "grok-4.5",
    "grok-4",
    "grok-3",
    "gemini-4-neon",
    "gemini-4-hydrogen",
    "gemini-4-carbon",
    "gemini-3.5-flash-lite",
    "gpt-4.1",
    "gpt-4o",
    "gemini-2.5",
    "claude-sonnet",
  ];
  for (const needle of preferred) {
    const found = search.find(
      (m) => m.id.includes(needle) || m.name.toLowerCase().includes(needle),
    );
    if (found) return found;
  }
  return search[0];
}

export class LiuliAgent {
  private runtime: ModelRuntime | undefined;
  private catalog: LiveModelCatalog | undefined;
  private session: AgentSession | undefined;
  private model: RuntimeModel | undefined;
  private preferredModel: string | undefined;
  private conversationId?: string;
  private running = Promise.resolve();
  private abortCurrent: (() => void) | undefined;
  private promptWaiters = new Map<
    string,
    { resolve: (value: string) => void; reject: (error: Error) => void }
  >();
  private loginAbort: AbortController | undefined;
  private wikiRoot = "";
  private readonly wikiTools = createWikiTools(() => this.wikiRoot);

  async start(): Promise<HealthResponse> {
    ensureHome();
    if (!this.runtime) {
      this.runtime = await ModelRuntime.create();
      this.catalog = new LiveModelCatalog(this.runtime);
    }
    const available = await this.runtime.getAvailable();
    this.model = pickModel(available, this.preferredModel, true);
    if (this.model && !this.session) {
      await this.recreateSession();
    }
    return this.health();
  }

  health(): HealthResponse {
    if (!this.runtime) {
      return { ok: false, error: "daemon 尚未就绪" };
    }
    if (!this.model) {
      return {
        ok: false,
        error: "没有可用模型。请在设置里登录一个供应商。",
      };
    }
    return {
      ok: true,
      model: this.model.id,
      provider: String(this.model.provider),
      vision: isVision(this.model),
    };
  }

  async abort(): Promise<void> {
    this.abortCurrent?.();
    if (this.session?.isStreaming) {
      await this.session.abort();
    }
  }

  cancelLogin(): void {
    this.loginAbort?.abort();
    for (const [id, waiter] of this.promptWaiters) {
      waiter.reject(new Error("Login cancelled"));
      this.promptWaiters.delete(id);
    }
  }

  answerPrompt(id: string, value: string): void {
    const waiter = this.promptWaiters.get(id);
    if (!waiter) throw new Error("没有等待中的登录提问");
    this.promptWaiters.delete(id);
    waiter.resolve(value);
  }

  listProviders(): ProviderInfo[] {
    if (!this.runtime) return [];
    return this.runtime.getProviders().map((provider) => {
      const authTypes: AuthKind[] = [];
      if (provider.auth.apiKey?.login) authTypes.push("api_key");
      if (provider.auth.oauth) authTypes.push("oauth");
      const status = this.runtime?.getProviderAuthStatus(provider.id);
      return {
        id: provider.id,
        name: provider.name,
        authTypes,
        configured: Boolean(status?.configured),
        source: status?.label ?? status?.source,
        loginLabel: provider.auth.oauth?.loginLabel ?? provider.auth.oauth?.name,
      };
    });
  }

  async listModels(): Promise<ModelsResponse> {
    if (!this.runtime) return { models: [] };
    const warning = await this.catalog?.refresh();
    const available = await this.runtime.getAvailable();
    return {
      warning,
      current: this.model ? modelKey(this.model) : undefined,
      models: available.map((m) => ({
        id: m.id,
        provider: String(m.provider),
        name: m.name,
        vision: isVision(m),
      })),
    };
  }

  async setModel(id: string): Promise<HealthResponse> {
    if (!this.runtime) throw new Error("daemon 尚未就绪");
    const available = await this.runtime.getAvailable();
    const next = available.find(
      (m) => m.id === id || modelKey(m) === id || m.name === id,
    );
    if (!next) throw new Error(`找不到模型 ${id}`);
    const gate = this.running.then(async () => {
      if (this.session) {
        try {
          await this.session.setModel(next);
        } catch (error) {
          // The SDK can also fail after updating its own model.
          this.model = this.session.model ?? this.model;
          throw error;
        }
      } else {
        await this.recreateSession(next);
      }
      this.model = next;
      this.preferredModel = modelKey(next);
      return this.health();
    });
    this.running = gate.then(
      () => undefined,
      () => undefined,
    );
    return gate;
  }

  async login(
    providerId: string,
    type: AuthKind,
    handlers: LoginHandlers,
    apiKey?: string,
    signal?: AbortSignal,
  ): Promise<void> {
    if (!this.runtime) throw new Error("daemon 尚未就绪");
    if (signal?.aborted) throw new Error("Login cancelled");
    this.cancelLogin();
    let pendingKey = type === "api_key" ? apiKey : undefined;
    const ac = new AbortController();
    this.loginAbort = ac;
    const onExternalAbort = () => ac.abort();
    signal?.addEventListener("abort", onExternalAbort, { once: true });

    try {
      const interaction = {
        signal: ac.signal,
        notify: (event: AuthEvent) => {
          console.log(`[liuli] login event ${event.type}`);
          handlers.onEvent(event);
        },
        prompt: async (prompt: AuthPrompt) => {
          console.log(`[liuli] login prompt ${prompt.type}: ${prompt.message}`);
          if (ac.signal.aborted || prompt.signal?.aborted) {
            throw new Error("Login cancelled");
          }
          if (prompt.type === "select") {
            const browser = prompt.options?.find(
              (option) =>
                option.id === "browser" || /browser/i.test(option.label),
            );
            if (browser) {
              console.log(`[liuli] auto-select ${browser.id}`);
              return browser.id;
            }
          }
          if (pendingKey && prompt.type === "secret") {
            const key = pendingKey;
            pendingKey = undefined;
            return key;
          }
          const id = randomUUID();
          const payload: LoginPromptPayload = {
            id,
            type: prompt.type,
            message: prompt.message,
            placeholder: "placeholder" in prompt ? prompt.placeholder : undefined,
            options:
              prompt.type === "select"
                ? [...prompt.options]
                : undefined,
          };
          handlers.onPrompt(payload);
          return await new Promise<string>((resolve, reject) => {
            const cleanup = () => {
              ac.signal.removeEventListener("abort", abort);
              prompt.signal?.removeEventListener("abort", abort);
            };
            const abort = () => {
              this.promptWaiters.delete(id);
              cleanup();
              reject(new Error("Login cancelled"));
            };
            this.promptWaiters.set(id, {
              resolve: (value) => {
                cleanup();
                resolve(value);
              },
              reject: (error) => {
                cleanup();
                reject(error);
              },
            });
            ac.signal.addEventListener("abort", abort, { once: true });
            prompt.signal?.addEventListener("abort", abort, { once: true });
          });
        },
      };
      try {
        await this.runtime.login(providerId, type, interaction);
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        if (!message.includes("Node.js environments")) throw error;
        await new Promise((resolve) => setTimeout(resolve, 250));
        await this.runtime.login(providerId, type, interaction);
      }
      const available = await this.runtime.getAvailable();
      if (!this.model) {
        this.model = pickModel(available, this.preferredModel, true);
        if (this.model) await this.recreateSession();
      }
    } finally {
      signal?.removeEventListener("abort", onExternalAbort);
      if (this.loginAbort === ac) this.loginAbort = undefined;
    }
  }

  async logout(providerId: string): Promise<void> {
    if (!this.runtime) throw new Error("daemon 尚未就绪");
    await this.runtime.logout(providerId);
    const available = await this.runtime.getAvailable();
    if (
      this.model &&
      !available.some((m) => modelKey(m) === modelKey(this.model as RuntimeModel))
    ) {
      await this.abort();
      const gate = this.running.then(async () => {
        this.model = pickModel(available, this.preferredModel, true);
        if (this.model) {
          await this.session?.setModel(this.model);
        } else {
          this.session?.dispose();
          this.session = undefined;
        }
      });
      this.running = gate.then(
        () => undefined,
        () => undefined,
      );
      await gate;
    }
  }

  async run(
    task: TaskRequest,
    handlers: RunHandlers,
    signal?: AbortSignal,
  ): Promise<string> {
    if (signal?.aborted) throw new Error("已取消");
    const gate = this.running.then(() => this.runExclusive(task, handlers, signal));
    this.running = gate.then(
      () => undefined,
      () => undefined,
    );
    return gate;
  }

  private async runExclusive(
    task: TaskRequest,
    handlers: RunHandlers,
    signal?: AbortSignal,
  ): Promise<string> {
    if (signal?.aborted) throw new Error("已取消");
    if (!this.session || !this.model) {
      const started = await this.start();
      if (!started.ok) throw new Error(started.error ?? "daemon 启动失败");
    }
    if (signal?.aborted) throw new Error("已取消");

    const session = this.session;
    if (!session) throw new Error("session 不可用");

    if (session.isStreaming) {
      await session.abort();
    }

    const continuing =
      task.keepSession === true &&
      Boolean(task.conversationId?.trim()) &&
      task.conversationId === this.conversationId &&
      (task.action === "explain" || task.action === "followup");
    // Commit ownership only after the model has completed this turn.
    this.conversationId = undefined;
    if (!continuing) {
      session.agent.state.messages = [];
      session.sessionManager.newSession();
    }

    this.wikiRoot = task.wikiRoot?.trim() ?? "";
    const useWiki =
      Boolean(this.wikiRoot) &&
      (task.action === "explain" || task.action === "followup");
    session.setActiveToolsByName(useWiki ? ["wiki_search", "wiki_read"] : []);

    const hasHistory = session.agent.state.messages.length > 0;
    const hasImage = Boolean(task.imageBase64) && !hasHistory;
    if (hasImage && this.model && !isVision(this.model)) {
      throw new Error(
        `当前模型 ${modelKey(this.model)} 不支持图像，请在设置里换成带视觉的模型`,
      );
    }

    if (
      (task.action === "explain" || task.action === "followup") &&
      !hasHistory &&
      !task.context?.trim() &&
      !task.text?.trim() &&
      !task.imageBase64
    ) {
      throw new Error("没有可继续的对话");
    }

    const prompt =
      task.action === "explain" || task.action === "followup"
        ? buildContinuePrompt({
            action: task.action,
            text: task.text,
            context: task.context,
            reading: task.reading,
            wikiAvailable: useWiki,
            seedContext: !hasHistory,
            targetLang: task.targetLang,
          })
        : buildUserPrompt({
            mode: task.mode,
            text: task.text,
            hasImage,
            targetLang: task.targetLang,
            sourceLang: task.sourceLang,
          });

    let full = "";
    const unsub = session.subscribe((event: AgentSessionEvent) => {
      if (
        event.type === "message_update" &&
        event.assistantMessageEvent.type === "text_delta"
      ) {
        const delta = event.assistantMessageEvent.delta;
        full += delta;
        handlers.onDelta(delta);
      }
    });

    let aborted = false;
    const abortThisTask = () => {
      if (aborted) return;
      aborted = true;
      void session.abort();
    };
    this.abortCurrent = abortThisTask;
    signal?.addEventListener("abort", abortThisTask, { once: true });

    try {
      if (signal?.aborted) {
        aborted = true;
        throw new Error("已取消");
      }
      await session.prompt(prompt, {
        expandPromptTemplates: false,
        images: hasImage
          ? [
              {
                type: "image",
                data: task.imageBase64 as string,
                mimeType: task.mimeType || "image/png",
              },
            ]
          : undefined,
      });
      const error = session.agent.state.errorMessage;
      if (error) throw new Error(error);
      if (aborted) throw new Error("已取消");
      this.conversationId = task.conversationId;
      return full;
    } finally {
      signal?.removeEventListener("abort", abortThisTask);
      unsub();
      if (this.abortCurrent === abortThisTask) {
        this.abortCurrent = undefined;
      }
    }
  }

  dispose(): void {
    this.cancelLogin();
    this.session?.dispose();
    this.session = undefined;
  }

  private async recreateSession(model = this.model): Promise<void> {
    this.session?.dispose();
    this.session = undefined;
    if (!model) return;
    const cwd = ensureHome();
    const agentDir = getAgentDir();
    const loader = new DefaultResourceLoader({
      cwd,
      agentDir,
      noExtensions: true,
      noSkills: true,
      noPromptTemplates: true,
      noThemes: true,
      noContextFiles: true,
      systemPromptOverride: () => SYSTEM_PROMPT,
      appendSystemPromptOverride: () => [],
      agentsFilesOverride: () => ({ agentsFiles: [] }),
    });
    await loader.reload();

    const { session } = await createAgentSession({
      cwd,
      agentDir,
      model,
      thinkingLevel: "off",
      modelRuntime: this.runtime,
      resourceLoader: loader,
      noTools: "builtin",
      customTools: this.wikiTools,
      tools: ["wiki_search", "wiki_read"],
      sessionManager: SessionManager.inMemory(cwd),
      settingsManager: SettingsManager.inMemory({
        compaction: { enabled: false },
        retry: { enabled: true, maxRetries: 2 },
      }),
    });
    session.setActiveToolsByName([]);
    this.session = session;
  }
}

import assert from "node:assert/strict";
import { test } from "node:test";
import { adapter, unknownProvider } from "../apps/server/src/engine/tanstack-agent.ts";

const spec = "deepseek/deepseek-v4.1-flash";

test("third-party OpenAI-compatible providers refuse to fall back to OPENAI_API_KEY", () => {
  const saved = {
    OPENAI_API_KEY: process.env.OPENAI_API_KEY,
    GROQ_API_KEY: process.env.GROQ_API_KEY,
    KILO_API_KEY: process.env.KILO_API_KEY,
    NVIDIA_NIM_API_KEY: process.env.NVIDIA_NIM_API_KEY,
    OPENROUTER_API_KEY: process.env.OPENROUTER_API_KEY,
  };
  try {
    process.env.OPENAI_API_KEY = "sk-openai-secret-must-not-leak";
    delete process.env.GROQ_API_KEY;
    delete process.env.KILO_API_KEY;
    delete process.env.NVIDIA_NIM_API_KEY;
    delete process.env.OPENROUTER_API_KEY;

    for (const [modelSpec, expectedEnv] of [
      ["groq/llama-3.3-70b-versatile", "GROQ_API_KEY"],
      ["kilo/nemotron", "KILO_API_KEY"],
      ["kilo-auto/free", "KILO_API_KEY"],
      ["nvidia/deepseek-ai/deepseek-v3.2", "NVIDIA_NIM_API_KEY"],
      ["nim/meta/llama-3.1-70b-instruct", "NVIDIA_NIM_API_KEY"],
      ["openrouter/openai/gpt-4o-mini", "OPENROUTER_API_KEY"],
    ] as const) {
      assert.throws(
        () => adapter(modelSpec),
        new RegExp(`Missing ${expectedEnv}`),
        `${modelSpec} must fail closed instead of leaking OPENAI_API_KEY`,
      );
    }
  } finally {
    for (const [k, v] of Object.entries(saved)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
  }
});

test("an unknown provider suggests the openai/ prefix only when a gateway is set", () => {
  const gateway = unknownProvider("deepseek", spec, "https://gateway.test/v1");
  assert.match(
    gateway.message,
    /^Unknown provider "deepseek" in "deepseek\/deepseek-v4.1-flash"\./,
  );
  assert.match(gateway.message, /use "openai\/deepseek\/deepseek-v4.1-flash"\.$/);

  for (const baseUrl of ["", "  "])
    assert.doesNotMatch(unknownProvider("deepseek", spec, baseUrl).message, /openai\//);
});

test("the unknown provider hint reads OPENAI_BASE_URL by default", () => {
  const previous = process.env.OPENAI_BASE_URL;
  try {
    delete process.env.OPENAI_BASE_URL;
    assert.doesNotMatch(unknownProvider("deepseek", spec).message, /openai\//);
    process.env.OPENAI_BASE_URL = "https://gateway.test/v1";
    assert.match(unknownProvider("deepseek", spec).message, /use "openai\//);
  } finally {
    if (previous === undefined) delete process.env.OPENAI_BASE_URL;
    else process.env.OPENAI_BASE_URL = previous;
  }
});

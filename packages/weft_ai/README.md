# weft_ai

The AI core every Sennit AI feature asks a model through.

- `LlmClient`: the port. `complete` and `stream` a chat completion
  (`LlmRequest`), `probe` an endpoint, `detectLimits` of a model.
  `HttpLlmClient` is the one implementation, over any `http.Client`.
- What sits behind it: OpenAI-style requests with their retries and
  timeouts (`llm_request.dart`), token budgets per feature
  (`llm_budget.dart`), model limits detection (`llm_limits.dart`), Sennit
  AI's gateway (`sennit_ai.dart`) and the editable prompts
  (`ai_prompts.dart`, stored through `AiPromptSettings`).
- `OnDeviceRuntime`: what the app implements to run a model on the phone.

The app binds the ports in `apps/weft/lib/services/ai/ai_binding.dart`:
that is the only place an HTTP client for AI is made. Tests use
`FakeLlmClient` from `package:weft_ai/testing.dart`, or `HttpLlmClient`
over a `MockClient` when the wire format is under test.

Step 3 of the modularization plan (`docs/architecture/modularization.md`).

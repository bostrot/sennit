/// The AI core: the [LlmClient] port every AI feature asks a model through,
/// and what sits behind it — chat completions over HTTP, timeouts, token
/// budgets, model limits, Sennit AI's gateway and the editable prompts.
library;

export 'src/ai_prompts.dart';
export 'src/llm_budget.dart';
export 'src/llm_client.dart';
export 'src/llm_limits.dart';
export 'src/llm_request.dart';
export 'src/on_device.dart';
export 'src/sennit_ai.dart';

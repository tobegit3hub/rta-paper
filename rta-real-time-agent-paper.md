# RTA: A Real-Time Agent Architecture for Full-Duplex Voice, Low-Latency Decision Routing, and Pluggable Harness Execution

<div class="authors">
<p class="author">tobegit3hub@gmail.com</p>
<p class="meta">Preprint · December 7, 2026 · Code: <a href="https://github.com/tobegit3hub/rt-agent">github.com/tobegit3hub/rt-agent</a></p>
</div>

<div class="abstract">
<p><b>Abstract.</b> Conversational agents are usually exposed through a turn-based text box: the user writes a prompt, waits for a streamed response, and reads the result. This interface makes the human responsible for translating intent into text and for monitoring the agent's intermediate output. We present RTA (Real-Time Agent), a system architecture that replaces this loop with continuous, interruptible voice input, low-latency decision routing, pluggable execution engines, and outcome-centric speech output. The human speaks whenever desired, interrupts at any time, pauses or cancels by voice, watches the artifact change in place, and listens to a short spoken summary when the task finishes.</p>

<p>The architecture separates four concerns that are usually entangled in a single agent loop: (i) a cloud full-duplex voice model that performs streaming ASR and turn delegation; (ii) a local orchestrator that owns audio, interruption, deduplication, cancellation, and event serialization; (iii) a low-latency decision model that routes each turn to local rules, an OpenAI-compatible LLM with tools, or a coding harness; and (iv) a dedicated speech-output path that sanitizes and speaks results without blocking the microphone. We describe a working Python implementation on macOS using Qwen-Audio-Live, DeepSeek Flash, Qwen3-TTS, and the DeepSeek Harness, covering the wire protocol, state machines, prompts, thresholds, fallbacks, and test suite. The implementation is 4,241 lines of application code plus 1,426 lines of tests, and all 110 unit tests pass. Two screen-recorded demonstrations show a 30-second page build and a two-minute in-place modification of an existing architecture page. We report a qualitative evaluation and a detailed latency/cost budget rather than claiming an unmeasured end-to-end speedup, and we discuss the limits of local barge-in, workspace isolation, and harness generality. The central thesis is that the next interaction bottleneck is human attention, and that a real-time agent should be designed around outcomes rather than around a transcript.</p>

<p class="keywords"><b>Keywords:</b> real-time agent; full-duplex speech; voice user interface; decision routing; coding agents; harness execution; human–AI interaction; outcome-centric interfaces.</p>
</div>

## 1. Introduction

The dominant interface for large language models is still a text box. A user types a request, a response streams back token by token, and the user reads it. This pattern is remarkably general, but it imposes a specific division of labor: the human must compress intent into a well-formed prompt, then monitor a long output to decide whether the model is on track. For coding agents, the mismatch is sharper. The agent may read files, run commands, and produce diffs, yet the human is expected to follow a terminal log or a chat transcript while the actual artifact—the page, document, or repository—changes elsewhere.

As models become more capable, the interface becomes the limiting factor. Three costs dominate. First, **expression cost**: the user must translate a goal into text, often iteratively. Second, **monitoring cost**: the user must watch intermediate tokens or tool calls to catch errors. Third, **context-switch cost**: the user must move attention between a conversation and the artifact being modified. A real-time agent should reduce all three.

RTA (Real-Time Agent) is a system architecture built around that goal. Its interaction contract is deliberately simple:

> The human speaks whenever desired, interrupts whenever desired, watches the artifact, and listens to the outcome.

The traditional language-model loop of "input + output" becomes "outcome + speech." Voice is not a replacement for text content; it is the control plane. The artifact is the shared state. The agent's job is to make the artifact correct and to tell the human, briefly, what changed.

This paper describes a complete implementation of that idea. The system is intentionally modest in hardware requirements—a macOS laptop, a microphone, FFmpeg, and network access to model APIs—but it combines components that are usually studied separately:

- a **full-duplex voice front-end** that streams audio, performs ASR, detects turns, and delegates work;
- a **local orchestrator** that implements interruption, pause/resume, cancellation, deduplication, and a single-writer event model;
- a **selective rewriting gate** that decides whether a spoken transcript needs cleanup before it becomes a prompt;
- a **low-latency decision router** that chooses among local rules, an LLM with tools, and a coding harness;
- a **pluggable harness layer** that can run a coding agent as an independent process, stream progress, cancel its process group, and summarize its output;
- a **dedicated speech-output path** that sanitizes Markdown and code, synthesizes speech, and yields immediately to barge-in.

The implementation is available at <a href="https://github.com/tobegit3hub/rt-agent">github.com/tobegit3hub/rt-agent</a>. It includes two recorded demonstrations: a 30-second voice-driven page build and a two-minute voice-driven modification of an existing AI-infrastructure architecture page. The code is deliberately explicit: thresholds, timeouts, prompts, event names, and fallback paths are visible in the source rather than hidden behind a framework.

### 1.1 Contributions

This paper makes the following contributions.

1. **An architecture for outcome-centric real-time agents.** We show how a full-duplex voice model, a local orchestrator, a decision router, and multiple execution engines can be composed without letting any one component block the audio loop. The architecture is summarized in Figure 1 and specified in Sections 3–10.

2. **A client-side delegation and interruption design.** The cloud voice model performs ASR and turn detection but delegates execution to a local process. Interruption is implemented locally with RMS-based barge-in, stale-event suppression, and a re-arming condition; pause/resume, spoken cancellation, and an ASR fallback are integrated into the same state machine (Section 5).

3. **A selective rewriting and three-way routing policy.** A fast decision model estimates whether a transcript needs rewriting and which execution class is appropriate. The policy includes a rewrite threshold, a harness confidence gate, explicit-intent detection, failure fallbacks, and automatic escalation after a bounded tool loop (Sections 6–8).

4. **A minimal, pluggable harness contract.** A harness is treated as an independent process that accepts a prompt, runs in a workspace, and emits NDJSON progress events. The contract is small enough to support multiple harnesses and to keep the voice loop responsive (Sections 8.5–8.7).

5. **A reproducible implementation and evaluation artifact.** We report module-level implementation details, a 110-test unit suite, two demonstrations, a latency budget, and an explicit list of what is not evaluated (Sections 13–14 and Appendices A–E).

### 1.2 Scope and non-goals

This is a system paper, not a new speech or language model. We do not claim a new ASR architecture, a new routing objective, or a formal user study. The evaluation is qualitative and mechanism-oriented: it documents what the implementation does, what the demos show, and which properties are tested. We deliberately avoid inventing end-to-end latency numbers that were not measured under controlled conditions; instead, we report the constants, critical paths, and skip mechanisms that determine latency (Section 12).

The paper is organized as follows. Section 2 reviews related work. Section 3 gives a system overview and requirements. Sections 4–10 describe the audio/session layer, turn-taking, rewriting, routing, execution engines, workspace/session management, and speech output. Sections 11–13 cover reliability, latency/cost, and implementation. Section 14 presents the demonstrations and test evidence. Sections 15–17 discuss implications, limitations, and conclusions. Appendices provide protocol examples, parameters, prompt translations, and reproduction instructions.

## 2. Background and Related Work

### 2.1 Full-duplex speech models

Traditional spoken-dialogue systems cascade ASR, a text dialogue manager, and TTS. Cascades are modular and inspectable, but they add latency at each boundary and often impose push-to-talk or strict turn boundaries. Recent speech-language models move toward end-to-end and full-duplex interaction. Qwen-Audio and Qwen2-Audio extend large language models with audio understanding [1, 2]. Moshi explores a speech-text foundation model designed for real-time dialogue [3]. GPT-4o and the OpenAI Realtime API expose low-latency speech-to-speech sessions with server-side turn detection [4, 12]. These systems make continuous listening and natural interruption technically plausible.

RTA does not train a new speech model. It treats the voice model as a **front-end service** with three responsibilities: streaming ASR, turn detection, and delegation. The model's output audio is used for short conversational replies, but routed task results are spoken by a separate TTS path. This separation is a deliberate engineering choice: a real-time conversational model is optimized for low-latency dialogue, while a coding task may outlive the model's current turn. Section 10 explains the failure mode that motivated the split.

### 2.2 Tool-using and coding agents

Tool use turns a language model into an agent that can read files, run commands, and verify changes. ReAct interleaves reasoning traces with actions [5]; Toolformer shows that models can learn when and how to call APIs [6]. Modern coding agents extend this pattern with long tool loops, repository context, and test execution. DeepSeek-V3 provides a strong open-weight model family with tool-calling support [7], and the implementation uses a hosted DeepSeek Flash endpoint for the focused execution route.

A coding **harness** goes further than a single tool loop. It is an independent agent process with its own planning, file editing, command execution, and verification loop. In RTA, the harness is not a function inside the LLM tool loop; it is a subprocess with its own context and lifetime. This distinction matters for latency and cancellation: the voice orchestrator can start a ten-minute harness run, keep listening, and kill the entire process group if the user says "stop."

### 2.3 Routing, cascades, and cost-aware inference

Model routing and cascades are well-established ideas in serving systems: send easy requests to a small model, escalate hard ones to a larger model, and use confidence estimates to decide. RTA applies the same intuition at the **task** level rather than the token level. The router chooses among:

- a local rule engine with no generative call;
- an LLM with tools for ordinary conversation and focused edits;
- a harness for complex, multi-file, long-horizon work.

The router is itself a low-latency decision model, queried through a structured endpoint rather than a free-form chat prompt. This design is closer to a classifier with calibrated probabilities than to a prompt chain. The implementation validates the response schema (choice, confidence, probabilities) and uses explicit thresholds and fallbacks (Section 7).

### 2.4 Human–AI interaction and outcome-centric interfaces

Work on mixed-initiative interaction and direct manipulation has long emphasized that users care about the state of the artifact, not the internal steps of the system. RTA makes this concrete for agents: the primary display is the page or repository being modified, the terminal is an observability surface, and speech is an ambient notification channel. The design follows three interaction principles: keep the human in control (interrupt, pause, cancel), keep the human informed (short progress and completion speech), and keep the human's attention on the outcome (artifact first, transcript second).

### 2.5 Gap addressed by this work

The literature offers strong components—full-duplex speech models, tool-using LLMs, coding harnesses, and routing techniques—but relatively little system-level guidance on combining them into a voice-first, outcome-centric loop. The engineering questions are concrete: Where should delegation happen? How should barge-in interact with a long-running subprocess? When should a transcript be rewritten? When is a harness worth its cost? How should a result be spoken without reading a diff? This paper addresses those questions with a working system, explicit policies, and a test suite.

## 3. System Overview

### 3.1 Design principles

RTA is organized around four principles.

**P1. Voice is the control plane, not the content plane.** Speech is well suited to expressing intent, steering, confirming, and interrupting. It is poorly suited to reading code, diffs, or long documents. The system therefore uses voice for control and short summaries, while the artifact carries the detailed content.

**P2. The artifact is the shared state.** The page, document, or repository is what the human and the agent both inspect. The terminal is a diagnostic surface, not the primary interface. This principle motivates the in-place editing demos and the "watch the page change" interaction.

**P3. Decide before generating.** Not every request deserves a generative call, and not every task deserves a harness. A low-latency decision model selects the cheapest sufficient execution path. Local rules handle obvious cases; an LLM with tools handles ordinary work; a harness handles long-horizon coding.

**P4. Stay quiet during execution; speak at the boundaries.** The agent announces that it has accepted a task, works without narrating every token, and speaks a short result when finished. The human is notified at the moments that matter, not continuously.

These principles are not independent. P1 makes P4 possible; P3 keeps P4's promises affordable; P2 gives the human something to look at while the agent works.

### 3.2 Runtime roles

The system has five runtime roles.

1. **Foreground voice model (cloud).** A full-duplex speech model performs streaming ASR, detects turns, produces short conversational replies, and emits `session.delegation.created` events for work that should be handled locally.
2. **Local orchestrator (Python process).** It captures and plays audio, maintains the interruption/pause/cancel state machine, normalizes delegations, runs the rewrite and routing pipeline, dispatches execution to worker threads, serializes WebSocket events, and speaks results.
3. **Decision model (cloud).** A low-latency structured-decision endpoint answers two questions: does this transcript need rewriting, and which execution class should handle it?
4. **Execution engines.** The local rule engine, the LLM API with local tools, and one or more harness processes.
5. **Speech output.** A dedicated TTS path synthesizes and plays results, with a generation token that invalidates stale audio after an interruption.



### 3.3 Control and data planes

It is useful to separate the system into a **control plane** and a **data plane**.

- The **control plane** carries user intent and system decisions: audio frames, transcripts, delegation events, routing decisions, progress events, cancellation signals, and spoken notices.
- The **data plane** carries the actual work product: file contents, command output, browser-rendered pages, diffs, and test results.

Voice belongs almost entirely to the control plane. The artifact belongs to the data plane. This separation explains why RTA can speak a one-sentence result while the terminal holds thousands of lines of tool output: the human does not need the data plane in their ears.

### 3.4 Terminology

**Delegation.** A `session.delegation.created` event from the foreground model indicating that the local application should handle a user request.

**Settle window.** The quiet period (default 1.0 s) after a delegation during which additional ASR text is merged before submission.

**Barge-in.** A user interruption detected locally by microphone energy while the system is speaking.

**Harness.** An independent coding-agent process that accepts a prompt, runs in a workspace, and emits progress events.

**Execute session.** A persistent conversation object shared by all `execute_with_llm` turns in one voice run.

**Workspace.** The user-specified project directory that serves as the default cwd and context boundary for file, command, and harness operations.


### 3.5 Requirements

Table 1 lists the requirements that guided the implementation and the sections where each is addressed.

<div class="table-caption"><b>Table 1.</b> Functional and non-functional requirements.</div>

| ID | Requirement | Design response | Section |
| --- | --- | --- | --- |
| R1 | Continuous, hands-free input | 16 kHz PCM streaming; no push-to-talk | 4–5 |
| R2 | Interruption at any time | Local RMS barge-in; stale-event suppression | 5.2–5.3 |
| R3 | Pause and resume | Global `R+T` hotkey or Enter; mute/unmute events | 5.4 |
| R4 | Spoken cancellation | Phrase and regex detection; process-group kill | 5.5 |
| R5 | Work in an arbitrary local directory | Required workspace; `chdir`; tool and harness cwd | 9 |
| R6 | Multiple execution backends | Direct rules, LLM API, pluggable harness | 7–8 |
| R7 | Low-latency, cost-aware routing | Structured decision model; thresholds; fallbacks | 6–7 |
| R8 | Spoken outcomes without blocking audio | Dedicated TTS; generation tokens; sanitization | 10 |
| R9 | Reliable under duplicate events | Active-task merge; 6 s idempotency cache | 11 |
| R10 | Observable and testable | Terminal traces; 110-test suite | 11, 13–14 |



## 4. Real-Time Audio and Session Layer

### 4.1 Platform and audio contract

The current implementation targets macOS. It uses `ffmpeg` with the `avfoundation` input device for microphone capture and `ffplay` for playback. The audio contract is fixed and deliberately simple:

The overall composition is summarized in Figure 1; the rest of this section zooms into the audio layer.

<figure class="fig-arch">
<img src="figures/fig1-architecture.svg" alt="RTA architecture: human, cloud voice model, local orchestrator, execution engines, artifact, and speech output">
<figcaption><b>Figure 1.</b> RTA architecture. The cloud voice model performs ASR and turn delegation; the local orchestrator owns interruption, routing, execution, and speech. The human interacts with the artifact directly, while speech carries control and outcome information. Solid arrows are control/data flow; the dashed orange path is synthesized speech; the dashed grey line is the network boundary.</figcaption>
</figure>

<div class="table-caption"><b>Table 2.</b> Audio contract.</div>

| Direction | Sample rate | Format | Frame | Notes |
| --- | --- | --- | --- | --- |
| Input | 16 kHz | 16-bit PCM, mono | 20 ms = 640 bytes | `ffmpeg -f avfoundation -i :default` |
| Output (front voice) | 24 kHz | 16-bit PCM, mono | streamed | `session.output_audio.delta` to `ffplay` |
| Output (TTS) | file | WAV/MP3 | whole utterance | Qwen3-TTS or macOS `say` |

The input frame size is derived as

<div class="equation"><i>B</i><sub>frame</sub> = 16,000 × 2 × 20 / 1,000 = 640 bytes.<span class="eqno">(1)</span></div>

Audio energy is measured with normalized RMS over signed 16-bit samples:

<div class="equation">RMS(<i>t</i>) = sqrt( (1/<i>N</i>) Σ<sub><i>i</i>=1</sub><sup><i>N</i></sup> (<i>s</i><sub><i>i</i></sub> / 32768)<sup>2</sup> ).<span class="eqno">(2)</span></div>

The RMS value is in `[0, 1]` and is used for barge-in detection (Section 5.2) and for deciding whether a decoded audio delta is audible before it is fed to the player.

### 4.2 Session configuration

After opening a WebSocket to the live endpoint, the client sends a `session.update` event:

```json
{
  "type": "session.update",
  "event_id": "<uuid>",
  "session": {
    "model": "qwen-audio-4.0-realtime-preview",
    "modalities": ["text", "audio"],
    "turn_detection": {"type": "duplex"},
    "delegation": {"type": "client"},
    "voice": "qingyou",
    "instructions": "<front-model instructions>"
  }
}
```

The URL carries the service entry model as a query parameter (`model=qwen-audio-3.1-live`), while `session.model` selects the foreground model. `turn_detection=duplex` enables simultaneous listening and speaking. `delegation=client` makes the foreground model emit delegation events instead of trying to execute long tasks itself. The client waits for `session.updated` with a 15-second deadline; an `error` or `session.closed` event aborts startup.

The voice front-end is configured with instructions that encode the division of labor. In English translation, the production prompt says: answer simple greetings, thanks, and self-introductions directly; delegate time/date queries, search, analysis, translation, writing, file operations, and code changes; say one short sentence before delegating; stay quiet after delegating; do not repeat the same delegation; and delegate the words "cancel" and "stop" as well. The exact translated prompt is given in Appendix C.1.

### 4.3 Event protocol

Table 3 lists the events used by the orchestrator. The names are provider-specific to Qwen-Audio-Live, but the roles generalize to other real-time voice APIs.

<div class="table-caption"><b>Table 3.</b> Core real-time session events.</div>

| Direction | Event | Role |
| --- | --- | --- |
| Client → server | `session.update` | Configure model, voice, duplex turn detection, client delegation |
| Client → server | `session.input_audio.append` | Stream a base64-encoded 20 ms PCM frame |
| Client → server | `session.input_audio.mute` / `unmute` | Pause or resume microphone streaming |
| Client → server | `session.commentary.append` | Return a routed result to the foreground as speakable context |
| Client → server | `session.thinking.append` | Send a short progress note to the foreground |
| Client → server | `session.close` | End the session and obtain usage |
| Server → client | `session.input_transcript.delta` | Streaming user transcript |
| Server → client | `session.output_transcript.delta` | Foreground text output |
| Server → client | `session.output_audio.delta` | Foreground 24 kHz PCM audio |
| Server → client | `session.delegation.created` | Task delegation with structured arguments and context |
| Server → client | `session.usage.updated` / `session.closed` | Billing seconds and closure |
| Server → client | `error` | Protocol or configuration error |

A delegated task is extracted from `session.delegation.created` by a defensive parser. It accepts `delegation_id` or `task_id`, reads `summary`, `arguments` (string or object), and `context.messages`, and prefers the **user's own ASR wording** over the foreground model's summary. This preference matters because the foreground model may paraphrase "introduce yourself" into "prepare a self-introduction," which looks like a generation task and can change the routing decision. The fallback order is: last user message in `context.messages`, then `arguments.request/text/query/task/input`, then `summary`, then `context.summary`. The extracted text is whitespace-normalized; an empty task is rejected.

For deduplication, each task is keyed by a punctuation- and whitespace-insensitive normalization:

<div class="equation"><i>key</i>(<i>x</i>) = lower(remove-punctuation-and-space(<i>x</i>)).<span class="eqno">(3)</span></div>

This key is used by the task manager to coalesce repeated delegations (Section 11.1).

### 4.4 Threading and the single-writer rule

Real-time audio cannot tolerate a slow network call on the audio thread. The implementation therefore uses a small number of well-defined execution contexts:

- **Main loop.** Sends microphone frames and receives server events; performs local barge-in detection; drains the outbox; manages the settle timer and ASR fallback; handles pause/resume commands.
- **Worker pool.** A `ThreadPoolExecutor` with default `max_workers=2` runs routing, the LLM tool loop, and harness subprocesses. Results and progress are written to an `Outbox`.
- **TTS path.** Result speech is synthesized and played from the worker that produced the result (or from a daemon thread for asynchronous cancellation notices). Playback is a child process and can be terminated immediately.
- **Harness subprocess.** The harness runs in its own process group; stdout and stderr are read by dedicated threads.
- **Audio subprocesses.** `ffmpeg` captures microphone audio; `ffplay` plays front-end or TTS audio.

The single-writer rule is important: worker threads never write directly to the WebSocket. They enqueue events in the `Outbox`; the main loop drains the outbox and sends every event. The main loop's own audio and control events are also sent only from the main loop. This prevents interleaved writes from multiple threads.

### 4.5 Microphone capture and backpressure

`Mic` spawns `ffmpeg` with:

```text
ffmpeg -hide_banner -loglevel error -nostdin \
  -f avfoundation -i ":default" \
  -ar 16000 -ac 1 -f s16le -
```

A reader thread buffers raw pipe bytes until a full 640-byte frame is available, then pushes frames into a bounded queue (`maxsize=100`, about two seconds). If the queue is full, the oldest frame is dropped before the new one is inserted. This is a deliberate backpressure policy: when the consumer is briefly slow, dropping stale audio is preferable to unbounded latency. `wait_ready` waits up to 4 seconds for the first frame; if `ffmpeg` exits early, the accumulated stderr is surfaced with a microphone-permission hint.

A `FileMic` class replays a 16 kHz PCM file in real time, appending three seconds of silence. It supports end-to-end testing without a microphone and is used by the `--replay` mode. The `--replay` path also disables the interactive hotkey and uses a six-second quiet period after playback to decide when to exit.

### 4.6 Playback and speaking state

The front-end player (`Player`) streams PCM into `ffplay` over stdin. If the process exits or the pipe breaks, it respawns and retries once. `speaking()` is not a server-side state; it is a local heuristic: the player is considered to be speaking if meaningful audio was fed within the last 0.6 seconds. `finish()` closes stdin so `ffplay` can drain its buffer; `stop()` terminates the process immediately. The TTS player (`TtsPlayer`) uses a separate mechanism: it synthesizes a complete file, plays it with `ffplay` or `afplay`, and uses a generation counter to invalidate stale synthesis after an interruption.

### 4.7 Endpoint and key resolution

The system supports two endpoint families: a shared MaaS entry (`maas.qianwenaiapi.com`) and a workspace-specific Aliyun endpoint (`{workspace}.{region}.maas.aliyuncs.com`). Command-line flags can override the base URL and the full WebSocket URL. The live URL receives a `model=` query parameter if absent.

API keys are resolved in a fixed order: an explicit `--key-file`, then `ALIYUN_API_KEY`, then `DASHSCOPE_API_KEY`, then candidate `.apikey` files (including an `RT_AGENT_KEY_FILE` override). DeepSeek keys are resolved from `DEEPSEEK_API_KEY` or `--deepseek-key-file`; the same key is used for the execute route and the harness. Keys are masked in self-check output. The harness does not inherit credentials from a separately running DeepSeek Harness web or TUI process; the key must be exported in the shell that launches `rt_agent.py`.

## 5. Turn-Taking, Interruption, and Cancellation

### 5.1 From delegation to a complete utterance

A delegation event is not submitted immediately. The foreground model may emit a delegation in the middle of a sentence, and the user may pause briefly before continuing. The orchestrator therefore holds the delegation and waits for the user to be quiet for `--input-settle` seconds (default 1.0). During this window, incoming `session.input_transcript.delta` events are accumulated. Short pauses do not split the task; the final submission uses the full accumulated transcript. Repeated delegations for the same turn do not keep pushing the deadline back.

Two cases are handled specially. A cancellation phrase is submitted immediately, because a user who says "stop" should not wait a second for the stop to take effect. An explicit harness request still waits for the settle window, but after submission it bypasses the decision model and is routed deterministically (Section 7.5).

### 5.2 Local barge-in

The foreground voice model does not expose a reliable server-side `response.cancel` event. RTA therefore implements interruption locally. While the front-end player or the TTS player is speaking, each captured frame is checked:

<div class="equation"><i>L</i><sub><i>t</i></sub> = RMS(<i>f</i><sub><i>t</i></sub>) &gt; τ, &nbsp; τ = 0.12, &nbsp; and &nbsp; <i>L</i><sub><i>t</i>-3</sub> ∧ <i>L</i><sub><i>t</i>-2</sub> ∧ <i>L</i><sub><i>t</i>-1</sub> ∧ <i>L</i><sub><i>t</i></sub>.<span class="eqno">(4)</span></div>

The four-frame requirement corresponds to roughly 80 ms of speech. Requiring four consecutive frames avoids triggering on a cough, a keyboard click, or a single loud transient. When the condition fires, `interrupt()` performs five actions atomically from the main loop's perspective:

1. `player.stop()` terminates the front-end `ffplay` process and discards buffered audio.
2. `tts.stop()` terminates any TTS playback and invalidates in-flight synthesis via the generation counter.
3. The state becomes `muted`; subsequent `session.output_audio.delta` and `session.output_transcript.delta` events for the old response are dropped.
4. `user_turn` is reset to false; the system waits for evidence that the user has actually started a new turn.
5. The main loop prints a barge-in notice and clears transient counters.

The implementation is intentionally local. It guarantees that the old sound stops immediately and that the rest of the interrupted response does not leak out later. It does **not** cancel the server's generation; the server may finish the turn and bill for it. This is a protocol limitation, not an implementation shortcut. A future voice provider that supports server-side cancellation could close this gap.

### 5.3 Re-arming after interruption

After a barge-in, the system must decide when the foreground model may speak again. A naive rule ("unmute after one second") would either cut off the user's new request or let the stale response resume. RTA uses four conditions:

- no active routed tasks remain (`pending_count() == 0`);
- the TTS player is not speaking;
- the user has produced transcript deltas since the interruption (`user_turn == true`);
- the old audio stream has been quiet for at least 0.8 seconds.

When all four hold, the muted flag is cleared. A separate `assistant_allowed()` check runs before feeding any audio or printing any assistant transcript; it also updates `last_output` only when the delta is audible. This prevents a silent or stale delta from resetting the quiet timer.

The re-arming logic is subtle because two clocks are involved: the server's stream clock and the user's turn clock. The implementation checks the quiet gap **before** recording the current delta, so a fresh reply that arrives after the required quiet gap is not swallowed by its own update.

### 5.4 Pause and resume

The microphone can be paused without ending the session. A global `R+T` chord, implemented with `pynput`, queues a toggle command; if `pynput` is unavailable or lacks macOS accessibility permissions, pressing Enter in the terminal performs the same toggle. On pause, the client sends `session.input_audio.mute`. On resume, it drains the local frame queue and sends `session.input_audio.unmute`. If the front-end player or TTS is still speaking at resume time, the resume path calls `interrupt()` so the user does not hear a stale half-sentence while trying to speak.

The hotkey implementation tracks pressed keys, fires only when the set is exactly `{r, t}`, and re-arms when both keys are released. This avoids key-repeat floods. The terminal Enter fallback is important: macOS microphone permissions are common, but accessibility/input-monitoring permissions for global hotkeys are easy to miss.

### 5.5 Spoken cancellation

Cancellation is detected by a conservative phrase matcher rather than by the language model. The phrase set includes English forms such as "cancel," "stop," "stop it," and "never mind," together with their Chinese equivalents for "cancel," "stop," "do not do it," and "forget it." A regex also accepts short variants with polite prefixes and objects ("cancel the current task"). The check fires only when the whole normalized utterance matches a cancellation pattern; a normal task such as "why does the stop button not work" is not treated as a cancellation.

When a cancellation is recognized, `TaskManager.cancel_all()` performs the following chain:

```text
cancel_all()
  → stop TTS
  → set each task's cancel_event
  → Router.cancel_active()
      → HarnessRunner.cancel_active()
      → LocalTools.cancel_active()
  → SIGTERM to the process group; SIGKILL after 3 s
  → speak "The current task has been stopped."
```

Repeated cancel commands within 3 seconds are debounced. If no task is active, the system says so instead of pretending to cancel. Cancellation of a synthetic ASR-fallback task skips commentary back to the foreground (to avoid a delegation loop) but still speaks the cancellation notice.

### 5.6 ASR fallback

The foreground model is not guaranteed to delegate every executable request. It may answer briefly, misunderstand the turn boundary, or simply stay silent. To avoid losing the user's request, the orchestrator maintains its own ASR buffer. If all of the following hold for 1.8 seconds, it routes the buffered ASR text directly:

- no delegation is pending;
- the ASR buffer is non-empty and has not already been routed;
- no delegation has arrived recently;
- no assistant text has arrived recently;
- the assistant has not spoken since the user's last turn.

The fallback creates a synthetic `Delegation` with an `asr_` identifier and a flag that suppresses commentary back to the foreground. This suppression is important: sending the result back as commentary could cause the foreground model to delegate the same task again. If a real delegation for the same normalized text arrives shortly after the synthetic task, the task manager recognizes the duplicate and ignores it.

### 5.7 Echo and speaker feedback

A full-duplex system with open speakers can hear its own output. The microphone may transcribe the agent's speech as user input, creating a self-conversation loop. The implementation does not attempt acoustic echo cancellation; it documents the problem and provides three practical mitigations: wear headphones, pause the microphone while the agent speaks, or disable barge-in. The barge-in threshold can also be raised. This is an honest limitation of a laptop-only setup and a natural target for future work (Section 16).

### 5.8 Main-loop algorithm

Algorithm 1 summarizes the main loop. The key invariant is that network I/O, worker completion, and timer-driven submissions are all handled by one thread, while long-running work is elsewhere.

<div class="algorithm">
<div class="alg-title"><b>Algorithm 1.</b> Real-time main loop (simplified).</div>
<pre>loop:
    drain outbox; send every queued event on the WebSocket
    if a direct_wait event arrived: unmute front voice; continue
    process pause/resume commands
    if recording:
        for two frames:
            frame = mic.get()
            if frame is None: break
            send input_audio.append(frame)
            if barge-in enabled and (player or TTS speaking)
               and RMS(frame) &gt; 0.12:
                loud_frames += 1
                if loud_frames &gt;= 4: interrupt(); break
            else: loud_frames = 0
    for up to eight server events:
        handle output audio/transcript, input transcript, delegation,
               usage, close, and errors
    if a delegation is pending and user quiet &gt;= 1.0 s:
        submit the accumulated transcript as one task
    if no delegation was routed and ASR buffer is stale for 1.8 s:
        submit a synthetic ASR delegation
    detect dead microphone or finished replay
    close idle transcript lines; finish idle playback</pre>
</div>

### 5.9 Timing summary

<div class="table-caption"><b>Table 4.</b> Turn-taking and interruption constants.</div>

| Constant | Default | Purpose |
| --- | --- | --- |
| Input settle | 1.0 s | Merge short pauses into one utterance |
| Barge-in RMS threshold | 0.12 | Detect user speech over playback |
| Barge-in frames | 4 × 20 ms | About 80 ms of consecutive speech |
| Playback "speaking" window | 0.6 s | Local heuristic for recent audible output |
| Re-arm quiet gap | 0.8 s | Avoid resuming the interrupted stream |
| ASR fallback delay | 1.8 s | Route a turn the foreground did not delegate |
| Cancel debounce | 3.0 s | Ignore repeated stop commands |
| Duplicate-delegation window | 6.0 s | Reuse a completed result |
| Delegation duplicate key | normalized text | Punctuation/space-insensitive matching |

## 6. Selective Rewriting

### 6.1 Why transcripts are not prompts

Spoken language is optimized for conversation, not for a coding model. A transcript may contain fillers ("um," "you know"), repetitions, self-corrections, vague references ("that thing from yesterday"), and missing constraints that were obvious to the speaker. Passing it directly to an execution model can lose requirements or produce a plausible but wrong interpretation.

Rewriting every transcript, however, adds a model call to every turn and introduces a new failure mode: the rewriter can change the user's intent. RTA therefore makes rewriting **selective**. The decision model first estimates the probability that rewriting is needed. The rewrite model is invoked only when that probability exceeds a threshold.

### 6.2 Rewrite gate

Let <i>x</i> be the ASR transcript and <i>P</i>(rewrite | <i>x</i>) the decision model's estimate. The rewrite model is called iff

<div class="equation"><i>P</i>(rewrite | <i>x</i>) ≥ 0.8.<span class="eqno">(5)</span></div>

The probability is obtained from the same `/systemone` endpoint as routing, but with a `noul` question type. The decision instructions say, in translation: rewrite when the transcript is highly colloquial, repetitive, referentially unclear, structurally disorganized, or missing obvious constraints; do not rewrite when it is already clear and concise; prefer under-rewriting to over-rewriting.

When the gate opens, the rewrite model is `qwen3.7-flash` with thinking disabled, temperature 0.2, and a maximum of 256 tokens. The output is cleaned by removing a leading label ("rewritten:", "output:", etc.), a surrounding code fence, or paired quotation marks; truncated outputs raise an error and fall back to the original. Both the original and the rewritten text are printed to the trace.

### 6.3 Rewrite prompt requirements

The rewrite system prompt has five explicit requirements, translated here:

1. Only reorganize expression; preserve the speaker's person and viewpoint. Do not turn the utterance into a third-person summary or a task decomposition.
2. Preserve every intent, constraint, time, place, quantity, object, deliverable, deadline, and format requirement, as well as the purpose or background. Do not add requirements or preferences the user did not state, and do not answer questions in the input.
3. Remove only fillers, verbal tics, repetition, greetings, tangents, and meta-phrases such as "please help me" or "as an AI." Resolve obvious references so that "that thing" or "what we discussed last time" is interpretable.
4. Every user requirement must appear in the output; do not merge or omit items. When there is a lot of information, a short paragraph is acceptable. Keep questions as questions rather than rewriting them into "confirm whether X."
5. Output only the rewritten prompt: no explanation, prefix, suffix, quotation marks, Markdown fences, or bullet lists unless the original is itself a multi-step task.

The prompt includes three style examples: a rambling request for a report, a tentative question about a plan, and a multi-step CSV script request. These examples are not copied into the output; they only demonstrate the desired compression and preservation behavior.

### 6.4 Output cleaning

`clean_output()` handles the common ways a model decorates its answer:

- drop a whole triple-backtick block if the entire output is fenced;
- remove a leading label such as "Rewrite:" or "Result:";
- remove one pair of matching quotes;
- collapse extra blank lines and trailing spaces.

If the model's `finish_reason` is `length`, the rewrite is rejected rather than truncated; a partial rewrite is worse than the original. If the cleaned result is empty, the rewrite is rejected. In both cases the router continues with the original text and records the failure in the trace.

### 6.5 Ordering with routing

The rewrite gate runs before the decision model, except for obvious local replies. If a greeting or a time query matches the local rule engine, the router returns immediately and skips both the rewrite decision and the routing decision. This is a significant latency and cost optimization: a simple "hello" never reaches a generative model.

If the rewrite gate is skipped (probability below threshold), routing uses the original text. If it opens and succeeds, routing uses the rewritten text. Explicit harness detection is applied to both the original and the rewritten text, so a user's "use the harness" instruction is not lost by rewriting.

### 6.6 Examples

<div class="table-caption"><b>Table 5.</b> Rewrite examples (English renderings of Chinese inputs).</div>

| Original transcript | Rewrite? | Result |
| --- | --- | --- |
| "Um, that report I mentioned yesterday, could you get it to me before end of day?" | Yes | "Please provide the report mentioned yesterday and deliver it before the end of today." |
| "Change the default plan on the subscription page to Pro." | No (<i>P</i> = 0.00) | Use the original text |
| "So... the plan we agreed on before, do we still need another revision?" | Yes | "Does the plan we agreed on earlier still need another revision?" |

The second row is taken from the 30-second demo's terminal trace. The rewrite probability was 0.00, below the 0.80 threshold, so the original wording was passed to routing. This is the intended behavior: a clear imperative should not incur a rewrite call.

## 7. Decision Routing

### 7.1 A structured decision endpoint

Routing is performed by a low-latency decision model exposed through a structured `/systemone` endpoint. The request for routing is:

```json
{
  "model": "decision-model",
  "state": "<text>",
  "questions": {
    "decision": {
      "type": "choice",
      "instructions": "<routing instructions>",
      "criteria": {
        "direct_reply": "<criteria>",
        "execute_with_llm": "<criteria>",
        "execute_with_harness": "<criteria>"
      }
    }
  }
}
```

The response contains an `answers.decision` object with a `choice`, a `confidence`, and a `probabilities` map over the three modes. The parser enforces the schema:

- `choice` must be one of `direct_reply`, `execute_with_llm`, `execute_with_harness`;
- `probabilities` must have exactly those three keys and sum to 1 within 1e-3;
- `confidence` must be a number in `[0, 1]`.

The router uses `choice` as the decision. The probability vector is validated and retained for inspection, but it is not re-normalized or used for a second argmax; doing so would silently override a calibrated classifier. The confidence value is used for one specific policy: a harness route whose confidence is below `--harness-min-confidence` (default 0.5) is downgraded to `execute_with_llm`.

### 7.2 Route definitions

The three routes are defined by the criteria in the prompt. Table 6 paraphrases them.

<div class="table-caption"><b>Table 6.</b> Routing classes.</div>

| Route | Intended use | Execution | Relative cost/latency |
| --- | --- | --- | --- |
| `direct_reply` | Greetings, thanks, identity, time/date; no model or tool needed | Local rule engine | Lowest; near-instant |
| `execute_with_llm` | Conversation, explanation, translation, writing, analysis, file reads/writes, commands, focused edits | DeepSeek Flash with thinking off + local tools | Medium; seconds |
| `execute_with_harness` | New complex modules, multi-file refactors, migrations, end-to-end debugging, tasks likely to exceed 50 tool steps, explicit harness request | `dsh --profile headless` or another harness CLI | Highest; tens of seconds to minutes |

The routing instructions explicitly say: "Prefer the lighter path; do not upgrade to harness merely because the input is long, complex-sounding, or important." This sentence is a cost-control mechanism as much as a classification instruction. Without it, a decision model tends to over-select the most capable backend.

### 7.3 Local direct replies

The local rule engine handles greetings, how-are-you, thanks, goodbye, acknowledgments, apologies, identity questions, compliments, time, and date. It strips polite prefixes ("please," "could you," "help me") and normalizes punctuation and whitespace before matching. Time and date responses use an injectable clock, which makes the tests deterministic. Replies are randomly selected from small phrase sets to avoid repetition.

Direct replies have two layers:

1. **Pre-decision local rules.** An obvious greeting or time query returns before the rewrite gate and before the decision model. No generative call occurs.
2. **Post-decision local rules.** If the decision model returns `direct_reply` but no local rule matches, the router returns a special `direct_wait` result: no LLM call, no TTS, and no commentary. The orchestrator unmutes the foreground model and lets its original voice answer the turn. This avoids both a canned "I don't know" and a double-spoken answer.

The second layer is a good example of designing around the whole system rather than a single component. The decision model is allowed to say "this is a direct reply" without requiring the local rule set to cover every possible direct reply. The fallback is not a worse model call; it is the foreground voice itself.

### 7.4 Failure fallbacks

A routing layer must assume that dependencies fail. Table 7 lists the fallback chain.

<div class="table-caption"><b>Table 7.</b> Routing fallbacks and escalation.</div>

| Condition | Behavior |
| --- | --- |
| Decision endpoint error | Fall back to `execute_with_llm` with confidence 0 |
| Harness disabled (`--no-harness-enabled`) | `execute_with_harness` is downgraded to `execute_with_llm`; metadata records `harness_disabled` |
| Harness chosen with confidence < 0.5 | Downgrade to `execute_with_llm`; metadata records `harness_fallback=low_confidence` |
| Explicit harness request, backend disabled | Use `execute_with_llm`; mark `harness_disabled` |
| `execute_with_llm` exhausts 50 tool steps | Escalate to harness with a note to inspect partial changes |
| Tool-loop escalation disabled or harness unavailable | Surface `ToolLoopExhausted` |

The escalation path is deliberately not a retry. The harness receives a prompt that says the focused executor already attempted the task but ran out of steps, and instructs it to inspect the workspace for partial changes before continuing. This avoids redoing work and reduces the risk of conflicting edits.

### 7.5 Explicit harness intent

Some users know they want a harness. A regex recognizes phrases such as "use the harness," "use dsh," "hand it to the execution agent," "run it through the harness," and Chinese equivalents. If the phrase is present in either the original or the rewritten text, the router bypasses the decision model and selects the harness immediately. If the harness is disabled, the same request falls back to `execute_with_llm` with a clear trace message.

The regex is intentionally conservative. It requires a harness/dsh/execution-agent noun near a use/run/hand-off verb, and it does not fire on a question such as "what is a harness?" The protocol tests include positive and negative examples for this reason.

### 7.6 Route algorithm

Algorithm 2 summarizes the routing logic.

<div class="algorithm">
<div class="alg-title"><b>Algorithm 2.</b> Route a delegated transcript.</div>
<pre>route(text):
    if text is empty: error
    if is_cancel(text): return cancel

    early = local_rule(text)
    if early is not None:
        record history; return direct_reply(early)

    text2 = text
    if rewriter is enabled:
        p = decision.rewrite_probability(text)
        if p &gt;= 0.8:
            try: text2 = rewriter.rewrite(text)
            except: keep original

    if is_harness_request(text) or is_harness_request(text2):
        if harness enabled: return run_harness(text2)
        else: return run_execute(text2, mark harness_disabled)

    try:
        decision = decision.decide(text2)
    except:
        decision = execute_with_llm (confidence 0)

    if decision.choice == direct_reply:
        local = local_rule(original) or local_rule(text2)
        if local: return direct_reply(local)
        else: return direct_wait

    if decision.choice == execute_with_llm:
        announce; return run_execute(text2)

    if decision.choice == execute_with_harness:
        if not harness enabled or confidence &lt; 0.5:
            announce; return run_execute(text2) with fallback metadata
        announce; return run_harness(text2)</pre>
</div>

### 7.7 Why not let one model do everything?

A single frontier model with tools can, in principle, answer greetings, write code, and run long tasks. In practice, using it for everything is a poor system design for voice:

- **Latency.** A long reasoning model is slow for "what time is it?" and for a one-line edit.
- **Cost.** A harness-class model is expensive for tasks that a small model can finish in one tool call.
- **Autonomy.** A harness may take many actions; using it for a single-file change increases the chance of unintended edits.
- **Reliability.** Different backends fail in different ways; a router with fallbacks is more robust than a single path.

The decision model is the mechanism that keeps the expensive path reserved for tasks that need it. The trade-off is that the router itself can be wrong. Section 16 discusses calibration and evaluation as future work.

<figure class="fig-medium">
<img src="figures/fig2-routing-log.jpg" alt="Terminal routing log showing rewrite probability, decision confidence, and announcement">
<figcaption><b>Figure 2.</b> A routing trace from the 30-second demo. The terminal shows the delegation, the rewrite decision (<i>P</i> = 0.00, below the 0.80 threshold), the decision (<code>execute_with_llm</code>, confidence 1.00), and the spoken announcement before execution.</figcaption>
</figure>

## 8. Execution Engines

### 8.1 The LLM API engine

The focused execution route uses an OpenAI-compatible chat endpoint. The default is DeepSeek Flash at `https://api.deepseek.com`, with `/chat/completions` appended by the client. The client disables thinking by default to reduce voice latency. For DeepSeek it sends `thinking: {"type": "disabled"}`; for Qwen-style providers it sends `enable_thinking: false`. Tools and `tool_choice: "auto"` are included when available.

`ChatClient.complete()` sends a non-streaming request with optional `tools`, `max_tokens`, and `temperature`. It accepts both string content and content-block arrays, joins text blocks, and returns a `ChatResult` containing content, tool calls, served model, usage, raw message, and finish reason. A non-JSON response or an HTTP error becomes an `AgentError` with a truncated body.

### 8.2 Persistent execute session

A single `ExecuteSession` is created when the voice process starts. Every `execute_with_llm` turn appends to the same message list, so follow-up questions and later edits see earlier user messages, assistant answers, tool calls, and tool results. The session has:

- a 12-character random session id;
- a system prompt that includes the workspace path;
- an `RLock` to serialize turns when more than one worker is active;
- a `seed()` method that copies prior direct/harness turns into the session on the first execute turn;
- `add_user()`, `add_assistant()`, and `turn_count()`.

The session is per voice run, not per task. This is what makes "change that again" work naturally: the second request can refer to the first edit without restating the entire context. The history object separately keeps a short rolling transcript (default six turns, up to twelve messages) for harness prompts and direct/harness context.

### 8.3 Tool loop

The focused executor runs a bounded loop of up to 50 tool-loop iterations. On each iteration:

1. Check the cancellation event.
2. Call the model with the current message list and tool schemas.
3. If the model returned tool calls, append an assistant message containing the calls; execute each call; append a tool result message with the output truncated to 8,000 characters; continue.
4. If the model returned content, record it as the assistant answer and stop.
5. If the model returned neither content nor tool calls, raise an empty-content error.

If the loop reaches the limit without a final answer, it raises `ToolLoopExhausted` with a detail string containing tool traces. The router may then escalate to the harness (Section 7.4). The final answer is sanitized into speech text, and the full tool detail is retained for the terminal.

### 8.4 Local tools

Table 8 lists the tools exposed to the focused executor. All paths are resolved relative to the workspace unless absolute. `read_file` caps output at 20,000 characters; `write_file` creates parent directories; `edit_file` requires `old_text` to occur exactly once; `run_command` uses `shell=True` with a workspace cwd and a capped timeout. Command output is capped at 20,000 characters before being returned, and the tool result is further capped at 8,000 characters when appended to the model context.

<div class="table-caption"><b>Table 8.</b> Local tools available to <code>execute_with_llm</code>.</div>

| Tool | Parameters | Behavior |
| --- | --- | --- |
| `list_directory` | `path` (default `.`) | Sorted listing; hides dotfiles except `.env.example`; caps at 120 entries |
| `read_file` | `path`, `max_chars` (default 12,000) | Reads UTF-8 with replacement; caps at 20,000 chars and appends a truncation note |
| `write_file` | `path`, `content` | Creates parent directories and writes the full content |
| `edit_file` | `path`, `old_text`, `new_text` | Replaces exactly one occurrence; errors if zero or multiple matches |
| `get_current_time` | none | Local date/time with weekday |
| `run_command` | `command`, `timeout_seconds` | Shell command in workspace; default 20 s, maximum 120 s; output cap 20,000 chars |

`run_command` can be disabled with `--no-command-tool`. The tool loop still works for read/edit/write tasks. Tool errors are returned to the model as text (`ERROR: ...`) rather than raising, so the model can correct itself. `TaskCancelled` is re-raised so a cancellation is not swallowed as a tool error.

### 8.5 The harness engine

The harness is an independent coding-agent process. The router prepares a prompt from the task text, the foreground hint, the conversation context, and—if escalating—a note that a previous focused attempt may have left partial changes. It then calls `HarnessRunner.run()`.

The default command is `dsh --profile headless` (DeepSeek Harness). The runner appends `--json` if it is not already present and appends the prompt as the last argv element:

```text
dsh --profile headless --json "<prompt>"
```

The process is started with `start_new_session=True`, `stdin=DEVNULL`, UTF-8 text pipes, and line buffering. Stdout and stderr are read by separate threads; stderr keeps the last 400 lines. The main run loop checks cancellation and timeout every 200 ms, consumes NDJSON lines, and emits progress messages at most every 12 seconds.

The NDJSON contract is intentionally small:

- `{"type":"final","text":"..."}` — the final answer;
- `{"type":"text","text":"..."}` — a chunk of the answer;
- `{"type":"status","phase":"turn_start"|"step_start","step":N}` — progress.

If a line is not JSON but is non-empty, it is treated as plain harness output and the first sentence is used as a progress hint. The final text is the last `final` event, or the concatenation of `text` chunks, or plain stdout. If the process exits non-zero and produced no text, the run raises an error with the last 1,200 characters of stderr. Otherwise the result carries the return code, stderr tail, duration, and command.

Cancellation is process-group based. `SIGTERM` is sent to the group; after 3 seconds, `SIGKILL`. This is necessary because a coding harness often spawns test runners, build tools, or language servers. Killing only the parent would leave orphan processes.

### 8.6 Harness result handling

Harness output is usually a log, diff, or test summary, not something to read aloud. The router sanitizes it and applies a two-level policy:

- if the sanitized speech is at most 300 characters, speak it directly;
- otherwise, ask the focused execute model (DeepSeek) to compress it into at most 80 Chinese characters, preserving file names, paths, and numbers and explicitly forbidding code/log reading.

The summarization call uses `max_tokens=220` and temperature 0.2. If summarization fails, the original sanitized text is used. If even that is empty, the system says "the task completed; detailed results are in the terminal." Short results skip the summary call to avoid an extra model round trip.

### 8.7 Multi-harness abstraction

The paper's title refers to "pluggable harness execution," not to concurrent multi-harness scheduling. The current repository instantiates one `HarnessRunner` by default, but the runner's contract is generic: a command, a prompt appended to argv, an optional `--json` flag, NDJSON progress, a workspace cwd, a timeout, and process-group cancellation. Any coding-agent CLI that accepts a prompt and emits compatible events can be used with `--harness-cmd`.

A multi-harness deployment would add a registry and a selection field:

```text
Decision router
  ├── direct rules
  ├── LLM API engine
  └── harness registry
        ├── dsh --profile headless
        ├── harness B (any CLI)
        └── harness C (any CLI)
```

The router would choose a harness by task type, cost, or user preference; the voice loop, TTS, session, and tool layers would remain unchanged. The current implementation demonstrates the contract, not a production scheduler. This distinction is stated explicitly to avoid overclaiming.

### 8.8 LLM API versus harness

<div class="table-caption"><b>Table 9.</b> Focused LLM execution versus harness execution.</div>

| Property | `execute_with_llm` | `execute_with_harness` |
| --- | --- | --- |
| Process model | In-process HTTP calls and tool loop | Separate process group |
| Context | Persistent chat session in the orchestrator | Harness-owned context plus a prompt |
| Tool budget | Up to 50 tool-loop steps | Harness-defined; overall timeout 600 s |
| Autonomy | Focused, bounded | Plans, edits, runs tests, iterates |
| Cancellation | Cancel event checked each step | Process-group SIGTERM/SIGKILL |
| Progress | Tool name per step | NDJSON status plus 12 s heartbeats |
| Best for | Conversation, single-file edits, verification | New modules, multi-file refactors, long tasks |
| Failure mode | Tool-loop exhaustion | Harness error, timeout, or no output |

The comparison clarifies why both engines exist. The focused engine is predictable, cheap, and fast for tasks that fit in a short tool loop. The harness is more capable but less predictable and more expensive. The router's job is to choose between them.

## 9. Sessions, Workspace, and Safety

### 9.1 Workspace as context boundary

The workspace is a required positional argument. At startup, the process resolves it, verifies that it is a directory, and `chdir`s into it. The execute system prompt includes the absolute workspace path. File tools resolve relative paths against it; `run_command` uses it as `cwd`; the harness uses it as `cwd`. This is what allows the agent to modify a static site, a document, or a code repository simply by being pointed at the directory.

The workspace is a **context boundary**, not a security boundary. `LocalTools._resolve()` accepts absolute paths, and `run_command` uses a shell. The harness runs with the user's file permissions. A malicious or confused model can therefore read or write outside the workspace, run destructive commands, or exfiltrate data if the host allows it. The implementation documents this and recommends running in a disposable repository, a container, or a virtual machine for untrusted tasks. Section 16 lists a permissioned sandbox as future work.

### 9.2 History and context

Two context mechanisms coexist:

- **ExecuteSession** keeps the full message list for the LLM route, including tool calls and tool results. It is seeded once with prior direct/harness turns and then grows for the life of the voice process.
- **History** keeps a short rolling transcript for harness prompts and for the decision/execute context. It stores at most `max(4, 2 × history_turns)` messages (default 6 turns → 12 messages) and exposes a `context_text()` that truncates to 1,200 characters from the end.

The harness prompt includes the context text followed by the task text; the execute route uses the seeded session rather than the rolling history. This split reflects different needs: the LLM route benefits from a structured message list, while a harness receives a single prompt and must be given the relevant context compactly.

### 9.3 Key handling and privacy

Keys are read from the environment or files and never printed unmasked. Audio is streamed to a cloud voice model; transcripts and task text are sent to the decision, rewrite, execute, and TTS services. Files are read and written locally, but their contents may be included in prompts to the execute model or harness. TTS audio is written to a temporary file and deleted after playback. There is no persistent conversation database. Users should treat the system as sending task content and relevant file excerpts to the configured cloud providers.

## 10. Speech Output

### 10.1 Why a dedicated TTS path

The foreground voice model is optimized for low-latency conversation. When a task runs for tens of seconds, the foreground turn may have ended; asking the same model to speak a late `commentary.append` is unreliable. The implementation therefore separates listening from result speech:

- the foreground model continues to handle ASR, turn detection, and short replies;
- routed results are spoken by a dedicated `TtsPlayer`;
- the result is also sent back as `session.commentary.append` so the foreground has context for the next turn;
- while the routed result is spoken, foreground audio is muted to avoid two voices overlapping.

The commentary backfill is skipped for synthetic ASR-fallback tasks, because feeding a result back to the foreground can trigger a duplicate delegation.

### 10.2 Sanitization

Before synthesis, result text goes through `sanitize_speech()`:

1. strip ANSI escape sequences;
2. normalize line endings;
3. replace fenced code blocks with "(code omitted)";
4. flatten Markdown links to their labels, inline code to its content, headings/quotes/bullets/rules to plain text, and emphasis markers to nothing;
5. collapse spaces and excess blank lines;
6. if the text exceeds the speech limit (default 600 characters), cut at the last sentence boundary in the final third and append an ellipsis.

This is a content-aware filter, not a generic truncation. A TTS voice should not read a diff, a file path table, or a Markdown heading. The sentence-boundary rule avoids cutting mid-clause.

### 10.3 Synthesis and playback

The default engine is Qwen3-TTS-Flash with voice "Cherry." The endpoint is derived from the MaaS base URL by stripping `/compatible-mode/v1` or `/api/v1` and appending `/api/v1/services/aigc/multimodal-generation/generation`. The payload contains the model, text (capped at 600 characters), voice, and a language type inferred from the CJK ratio ("Chinese" if the text has at least four CJK characters and at least floor(len(text)/10) of them, otherwise "English"). The response may contain base64 audio data or a URL; the player accepts both.

If Qwen TTS fails, the player falls back to macOS `say -v Tingting`. If neither is available, it logs a warning and returns false. Audio is written to a temporary WAV or MP3 file, played with `ffplay` (or `afplay`), and deleted in a `finally` block.

### 10.4 Generation tokens and interruption

`TtsPlayer` keeps a monotonically increasing `_generation` counter. `stop()` increments the counter and terminates the current playback process. A synthesis request captures the generation before starting; after the network call and before playback, it checks that the generation is unchanged. If the user interrupted in the meantime, the audio is discarded. The playback loop checks the generation and the task's cancel event every 50 ms. This is what prevents an old result from "coming back" seconds after a barge-in.

### 10.5 Announcements and result policy

Before executing an LLM or harness task, the router randomly selects a short spoken notice from a phrase set (seven for execute, five for harness, three for escalation), avoiding an immediate repeat. The notice covers the latency between acceptance and the first result: the user hears "Okay, I'll handle it" and knows the task was received.

<div class="table-caption"><b>Table 10.</b> Speech-output policy.</div>

| Situation | Behavior |
| --- | --- |
| Before execute/harness | One randomized short announcement |
| Tool loop progress | No speech; progress goes to `thinking.append` and terminal |
| Execute completion | Stop front audio immediately; speak sanitized result |
| Harness result ≤ 300 chars | Speak directly |
| Harness result &gt; 300 chars | Summarize to ≤ 80 chars, then speak |
| User cancel | Stop TTS; speak "The current task has been stopped." |
| Execution error | Speak "Sorry, ..." and keep details in terminal |
| No local direct rule | `direct_wait`: no TTS; let the foreground voice answer |

The announcement is not mere polish. In a voice interface, silence is ambiguous: the user may think the agent did not hear them. A short acknowledgment is a cheap way to signal acceptance before the expensive work begins.

<figure class="fig-tall">
<img src="figures/fig3-barge-in.jpg" alt="Terminal crop showing a detected user interruption and the completed task">
<figcaption><b>Figure 3.</b> A barge-in trace from the two-minute demo. The terminal shows the tool result being read, the notice "user interruption detected; stop playback," and the completed task. The local player is stopped immediately; the old response's remaining audio and transcript are discarded.</figcaption>
</figure>

## 11. Reliability and Concurrency

### 11.1 Duplicate delegations

The foreground model can emit the same delegation more than once for a single user turn. If the system simply executes each event, the user may hear the result twice, and the duplicate result can trigger another delegation, creating a loop. `TaskManager` handles this at three levels:

1. **Active-task merge.** If a task with the same normalized key is still active, the new delegation is attached to it, and the task's `synthetic` flag is cleared if the new delegation is real. The result is spoken once.
2. **Idempotency cache.** Completed results are stored for 6 seconds. A duplicate real delegation in that window is ignored silently, because replying with commentary again can trigger another foreground delegation. A duplicate synthetic (ASR-fallback) delegation replays the spoken answer.
3. **Cancel debounce.** Repeated cancel commands within 3 seconds are ignored.

The cache is bounded to 50 entries; the oldest entry is evicted when full. The active map is keyed by the normalized text, so punctuation and whitespace differences do not create separate tasks.

### 11.2 Single-writer event model

Worker threads produce progress and result events; they do not write to the WebSocket. The `Outbox` is a thread-safe queue. The main loop drains it before sending audio, so events are applied in a deterministic order relative to the audio stream. `thinking.append` and `commentary.append` payloads are truncated (500 and 1,000 characters respectively) to keep the real-time channel small.

Progress callbacks are throttled to one event per 0.4 seconds, except for the 12-second "still running" heartbeats from the harness. This avoids flooding the foreground with a `thinking` event for every tool step.

### 11.3 Cancellation chain

Cancellation must stop four things: the LLM tool loop, the harness process, a running command, and TTS playback. The implementation uses a shared `threading.Event` per task, checked at each tool step and each harness read iteration. `Router.cancel_active()` calls the harness and tool cancellation methods, which kill the active process group. `TtsPlayer.stop()` kills playback and invalidates synthesis. The task manager then sets `cancelled_by_user`, reports once, and removes the task from the active map.

The process-group kill is a two-stage escalation:

```text
SIGTERM to process group
  → wait up to 3 s
  → SIGKILL to process group
  → fallback to terminate/kill if the group lookup fails
```

This handles harnesses that spawn test runners, build systems, or language servers, and it avoids orphaned processes after a voice cancellation.

### 11.4 Timeouts

<div class="table-caption"><b>Table 11.</b> Default timeouts.</div>

| Component | Timeout |
| --- | --- |
| Decision endpoint | 30 s |
| Rewrite decision / rewrite model | 30 s |
| DeepSeek execute request | 120 s |
| Harness process | 600 s |
| TTS synthesis/playback request | 45 s |
| `run_command` | 20 s default, 120 s maximum |
| `session.updated` handshake | 15 s |
| Harness progress heartbeat | every 12 s of inactivity |
| Harness cancel grace period | 3 s before SIGKILL |

### 11.5 Error taxonomy

The implementation defines three exception types:

- `AgentError`: a failure whose message is safe to print or speak;
- `TaskCancelled`: a user or shutdown cancellation;
- `ToolLoopExhausted`: a focused execution that used its tool-call budget, carrying a detail string.

Tool failures are converted to text results so the model can recover. Network/HTTP errors become `AgentError` with a truncated response body. A worker catches all other exceptions and turns them into an `AgentError`, so a single task cannot kill the voice loop. Speech and announcement failures are best-effort and logged, never fatal.

### 11.6 Test suite

The repository contains 110 unit tests in eight files, totaling 1,426 lines. They use fakes for the decision client, chat client, rewriter, harness, tools, and speaker, so the tests run without network access or audio hardware. The suite ran in about 0.4 seconds on the development machine and all tests passed.

<div class="table-caption"><b>Table 12.</b> Test coverage by area.</div>

| Test file | Focus |
| --- | --- |
| `test_direct.py` | Greetings, thanks, identity, time/date, polite prefixes, misses |
| `test_protocol.py` | Delegation extraction, cancel detection, Markdown sanitization, harness NDJSON |
| `test_rewrite.py` | Output cleaning, truncation errors, empty output, prompt construction |
| `test_router.py` | All routes, rewrite thresholds, direct wait, history, announcements, fallbacks, escalation, session reuse |
| `test_services.py` | Rewrite probability parsing, thinking flags for DeepSeek/Qwen payloads |
| `test_tasks.py` | Commentary, duplicate coalescing, cancel reporting/debounce, synthetic tasks, progress |
| `test_tools.py` | File tools, unique-match editing, command toggle, unknown tools, schemas |
| `test_tts.py` | Endpoint derivation, language detection, disabled playback, safe stop |

The tests are mechanism tests, not end-to-end audio tests. There is no automated microphone/speaker test, no network integration test, and no browser automation. The demos provide end-to-end evidence but are not repeated trials. Section 14.4 discusses this limitation.

### 11.7 Observability

The terminal trace is the primary observability surface. It prints:

- delegation and submission text;
- rewrite probability and before/after text;
- routing decision and confidence;
- tool names and argument summaries;
- harness progress;
- speech text;
- cancellation and errors;
- session usage seconds at exit.

The foreground also receives short `thinking.append` progress events, so the voice model can acknowledge work without speaking. There is no metrics backend, distributed tracing, or structured log sink; the current system is a single-user local tool. A production deployment would add event IDs, latencies, route outcomes, and cost accounting.

## 12. Latency and Cost Analysis

### 12.1 What determines latency

Real-time latency is not one number; it is a chain of waits. Table 13 lists the main waits and how the design mitigates them.

<div class="table-caption"><b>Table 13.</b> Latency budget and mitigations.</div>

| Wait | Default | Why it exists | Mitigation |
| --- | --- | --- | --- |
| Input settle | 1.0 s | Merge short pauses into one utterance | Cancel bypasses it; early direct skips it |
| Rewrite decision | One light call | Decide whether rewriting is needed | <i>P</i> &lt; 0.8 skips rewriting; direct skips both |
| Rewrite model | One flash call | Clean disfluent speech | Only above threshold; failure uses original |
| Decision model | One structured call | Select the execution class | Early direct skips it; error falls back to LLM |
| DeepSeek first call | One chat call | Produce an answer or first tool call | Thinking disabled; concise answers |
| Tool loop | Up to 50 steps | Read, edit, run, verify | Bounded; exhaustion escalates to harness |
| Harness | Up to 600 s | Long-horizon coding | Cancellable; 12 s heartbeats |
| TTS synthesis | One HTTP call + playback start | Speak the result | Announcement covers start; short results only |

The largest deliberate wait is the 1.0-second settle window. It is a UX trade-off: waiting briefly produces a coherent task, while submitting immediately risks splitting a sentence. The implementation reduces the cost of this wait by allowing cancellation to bypass it and by skipping it entirely for obvious direct replies.

### 12.2 Critical path

For a routed task, the critical path is:

```text
speech end → settle 1.0 s → rewrite decision → optional rewrite
           → decision → announcement → execution → sanitize → TTS → playback
```

For a simple greeting that matches a local rule, the path is:

```text
speech end → settle 1.0 s → local rule → commentary/TTS
```

The early-direct path avoids the rewrite decision, the rewrite model, the routing decision, and the execution model. It still waits for the settle window unless the utterance is clearly complete; this is a deliberate simplicity choice. A future VAD-based end-of-turn detector could shorten it.

### 12.3 Cost tiers

<div class="table-caption"><b>Table 14.</b> Relative cost tiers.</div>

| Route | Generative calls | Tool/harness work | Relative cost |
| --- | --- | --- | --- |
| Local direct | None | None | Minimal |
| Rewrite only | Decision + rewrite | None | Low |
| `execute_with_llm` | Decision + one or more chat calls + TTS | File/command tools | Medium |
| `execute_with_harness` | Decision + harness model calls + optional summary + TTS | Full coding agent process | High |

The router's cost-aware policy is the main cost-control mechanism. Without it, the harness would be selected for tasks that a single tool call can complete, increasing both token cost and the risk of unintended edits.

### 12.4 What is not measured

This paper does not report controlled end-to-end latency, word error rate, task success rate, or cost per task. Those measurements require a fixed audio corpus, repeated runs, a controlled network, and a user study. The demos are single runs on a development machine. Section 14.4 treats this as a threat to validity. The constants and mechanisms in Table 13 are exact; the wall-clock behavior of a particular deployment will depend on network conditions, model load, and task complexity.

## 13. Implementation

### 13.1 Module map

Table 15 lists the application modules and their responsibilities. The code is 4,241 lines in `rt-developer/` plus a 637-line predecessor in `simple-voice-agent/`; the test suite is 1,426 lines.

<div class="table-caption"><b>Table 15.</b> Module map and line counts.</div>

| Module | Lines | Responsibility |
| --- | ---: | --- |
| `rt_agent.py` | 1,074 | CLI, endpoint/key resolution, live session loop, check/route modes |
| `rt_agent/__init__.py` | 13 | Package metadata |
| `rt_agent/audio.py` | 275 | PCM microphone, `ffplay` player, file replay, RMS, dependency checks |
| `rt_agent/direct.py` | 153 | Local zero-latency reply rules |
| `rt_agent/errors.py` | 19 | `AgentError`, `TaskCancelled`, `ToolLoopExhausted` |
| `rt_agent/hotkey.py` | 54 | Global `R+T` hotkey with `pynput` |
| `rt_agent/protocol.py` | 261 | Delegation parsing, cancellation, speech sanitization, NDJSON parsing |
| `rt_agent/rewrite.py` | 107 | Rewrite prompt, output cleaning, rewrite client wrapper |
| `rt_agent/router.py` | 621 | Routing, execute/harness dispatch, escalation, announcements |
| `rt_agent/services.py` | 974 | Decision, chat, session, harness, tools, HTTP, key resolution |
| `rt_agent/tasks.py` | 327 | Task pool, outbox, deduplication, cancellation |
| `rt_agent/tts.py` | 314 | Qwen TTS, `say` fallback, playback, generation tokens |
| `rt_agent/ui.py` | 49 | Terminal transcript printing and banners |
| `simple-voice-agent/voice_agent.py` | 637 | Predecessor minimal full-duplex voice demo |

### 13.2 Dependencies and platform

The runtime dependencies are `websockets>=15` and `pynput>=1.8`; the rest is Python standard library. `ffmpeg` and `ffplay` are external binaries. The current platform is macOS because of `avfoundation`, `say`, and the global hotkey permissions. The harness requires a `dsh` CLI on `PATH`; `--no-harness-enabled` removes that dependency.

### 13.3 Entry points

The main entry point supports four modes:

- **Live voice** (default): `python3 rt_agent.py /path/to/project`.
- **Self-check**: `--check` verifies dependencies, keys, endpoints, decision ping, and DeepSeek ping.
- **One-shot route**: `--route "text"` runs a full route without audio; `--json` emits a machine-readable result.
- **Replay**: `--replay file.pcm` replaces the microphone with a 16 kHz PCM file and appends silence.

Useful flags include `--no-harness-enabled`, `--no-playback`, `--tts say|qwen|off`, `--input-settle`, `--rewrite-threshold`, `--tool-steps`, `--harness-min-confidence`, `--announce/--no-announce`, and `--verbose`.

### 13.4 Configuration

Table 17 in Appendix B lists the full parameter set. The defaults are chosen for a laptop voice session: 1.0-second settle, 0.8 rewrite threshold, 50 tool steps, 600-second harness timeout, 600-character speech limit, two workers, and a 6-second idempotency window.

### 13.5 Repository map

```text
rt-agent/
  README.md, README-zh.md
  rt-developer/
    rt_agent.py
    rt_agent/{audio,direct,errors,hotkey,protocol,rewrite,router,
              services,tasks,tts,ui}.py
    tests/test_{direct,protocol,rewrite,router,services,tasks,tools,tts}.py
  simple-voice-agent/voice_agent.py
  videos/{...30s.gif,.mp4,.mov, ...architecture.mp4,.mov}
  demo/ai_infra_architecture/{index.html, ai-infra-architecture.png}
  tokenplan-website/   # page built in the 30-second demo
  blog/                # accompanying technical article
```

### 13.6 Reproducibility

A reader can reproduce the unit-test evidence without any API keys:

```bash
cd rt-developer
python3 -m unittest discover -s tests -v
```

A live run requires `ALIYUN_API_KEY` for Qwen live/decision/TTS and `DEEPSEEK_API_KEY` for execute/harness:

```bash
export ALIYUN_API_KEY=sk-...
export DEEPSEEK_API_KEY=sk-...
python3 rt_agent.py /path/to/project
```

The `--check` mode validates the setup before a voice session. The harness requires `dsh` on `PATH` and the DeepSeek key exported in the same shell.

## 14. Evaluation

### 14.1 Evaluation questions

Because this is a system paper, evaluation focuses on mechanism and demonstration rather than on a controlled benchmark. We ask:

- **EQ1.** Does the system support continuous voice, interruption, pause/resume, and cancellation in a real session?
- **EQ2.** Does the routing layer choose plausible backends, and do the fallbacks behave as specified?
- **EQ3.** Can the agent modify an existing artifact in place and speak a result without blocking the audio loop?
- **EQ4.** Which behaviors are covered by automated tests, and which are not?

### 14.2 Demonstration 1: a 30-second page build

<figure>
<img src="figures/fig4-demo-30s.jpg" alt="30-second demo: terminal on the left, Token Plan page on the right">
<figcaption><b>Figure 4.</b> The 30-second demo. The left pane is the real-time agent terminal (delegation, rewrite decision, routing, tool calls); the right pane is the Token Plan page being modified in place. The browser refreshes as the agent edits the source.</figcaption>
</figure>

The first demo starts a Vite dev server for a Token Plan page, launches the agent in the project directory, and speaks a request to change the default subscription plan to Pro. The terminal trace shows:

```text
Received delegation (waiting 1.0 s for complete speech): change the default plan on the subscription page to Pro.
Submitted task: change the default plan on the subscription page to Pro.
[rewrite-decision] P(rewrite)=0.00, threshold=0.80
[rewrite] below threshold; using original text
[progress] decision: execute_with_llm (confidence 1.00)
[announce] Okay, I'll handle it.
[progress] tool: run_command
[progress] tool: list_directory
[progress] tool: read_file
[progress] tool: edit_file
```

The right pane changes after the edit. The demo demonstrates EQ1 and EQ3: the task is delegated, routed to the focused engine, executed with tools, and reflected in the artifact. It also demonstrates the selective rewrite gate: a clear imperative produces <i>P</i> = 0.00 and is not rewritten.

The demo is a single run. It does not establish how often the router would choose the right backend across a distribution of tasks, nor does it measure end-to-end latency. It is evidence that the mechanism works, not a performance benchmark.

### 14.3 Demonstration 2: a two-minute in-place architecture edit

The second demo modifies an existing single-file AI Infra architecture page. The user asks for a sequence of copy and component changes; the agent reads `index.html`, locates text, edits it, and the browser refreshes. Two moments are especially relevant.

First, the terminal records a barge-in:

```text
⚡ user interruption detected; stop playback
✓ completed: change the title of the AI Infra architecture page to ...
```

The old audio stops immediately; the task result is still completed and spoken. This is the intended behavior: an interruption ends the *speech*, not necessarily the *work*. The user can interrupt to ask a new question while the previous task continues, or say "cancel" to stop the work.

Second, the terminal records an ASR fallback:

```text
No delegation received; routing ASR directly: change the MaaS-layer API gateway to AI gateway.
Delegation: change the MaaS-layer API gateway to AI gateway.
[rewrite-decision] P(rewrite)=0.00, threshold=0.80
[progress] decision: execute_with_llm (confidence 0.93)
[announce] Okay, I'll handle it.
```

The foreground model did not delegate this turn, but the orchestrator's ASR buffer did. The fallback created a synthetic task and routed it. A real delegation for the same text is then coalesced by the task manager's active-key and idempotency rules, which prevents a second spoken result. This demonstrates the interaction between the fallback, deduplication, and commentary suppression.

<figure>
<img src="figures/fig5-ai-infra.jpg" alt="Final AI Infra architecture page after in-place voice edits">
<figcaption><b>Figure 5.</b> The artifact after the two-minute walkthrough: a single-file AI Infra architecture page, edited in place through voice. The human inspects the page, not the terminal transcript. Original export: 3200 × 2030 PNG.</figcaption>
</figure>

### 14.4 Unit-test evidence

The 110 tests cover the mechanism-level claims in this paper:

- routing classes, rewrite thresholds, direct-wait behavior, history passing, announcements, decision failures, harness confidence fallbacks, explicit harness requests, disabled harness behavior, and escalation;
- delegation extraction, cancellation detection, Markdown sanitization, NDJSON parsing, and speech text clipping;
- duplicate coalescing, idempotency, synthetic tasks, cancellation reporting, and progress events;
- file tools, unique-match editing, command toggling, and tool schemas;
- TTS endpoint derivation, language detection, and safe stop behavior.

The suite does not cover:

- real microphone capture, speaker playback, or echo;
- real WebSocket sessions with Qwen-Audio-Live;
- real DeepSeek/Qwen calls;
- browser rendering or Vite reloads;
- user-perceived latency or task success across a distribution.

Those gaps are why the paper reports a qualitative evaluation rather than a benchmark.

### 14.5 Evidence summary

<div class="table-caption"><b>Table 16.</b> Evidence for the paper's claims.</div>

| Claim | Evidence | Strength |
| --- | --- | --- |
| Continuous voice and barge-in | Demo 1/2 traces; local state machine; unit tests for tasks/protocol | Demonstrated, not measured |
| Pause/resume and spoken cancel | Implementation; manual demo; cancellation tests | Demonstrated |
| Selective rewriting | Routing tests; demo trace with <i>P</i> = 0.00 | Mechanism tested |
| Three-way routing and fallbacks | Router tests (35 tests) with fakes | Strong at unit level |
| In-place artifact editing | Demo 1/2 screen recordings; final page | Demonstrated |
| Pluggable harness contract | Harness runner; NDJSON parser tests; actual `dsh` run in demo 2 | Demonstrated for one harness |
| Speech output without blocking audio | Separate TTS path; generation token; TTS tests | Mechanism tested |
| Overall task success / latency | Not measured systematically | Weak / future work |

### 14.6 Threats to validity

**Single environment.** All evidence comes from macOS on one development machine with a specific Qwen/DeepSeek model version and network. Results may differ on other platforms, providers, or model snapshots.

**Single-run demos.** The two videos are illustrative, not repeated trials. They may be selective. We do not claim a success rate.

**No user study.** The outcome-centric interaction claim is a design argument supported by demos, not a measured improvement in user attention, trust, or task time.

**Router ground truth.** The unit tests use fakes and expected choices; they verify the routing logic, not the decision model's accuracy on a representative task distribution.

**Code coverage.** The 110 tests exercise the mechanisms but not the audio stack, network, or browser. A passing suite is necessary but not sufficient for a production claim.

## 15. Discussion

### 15.1 Why separate the voice model from the executor?

A single model that listens, plans, edits code, and speaks would be elegant, but it conflates three different latency and reliability requirements. Listening requires continuous, low-latency audio. Planning and editing require long-horizon context and tools. Speaking a result requires a voice that can outlive the current turn. Separating these roles lets each component be chosen and scaled independently. The cost is orchestration complexity; the benefit is that a long coding task does not degrade the audio loop.

### 15.2 Multi-engine routing as a scheduling problem

The three routes are a small scheduler. The decision model estimates task class and confidence; the router applies cost and capability constraints. This is closer to a serving-system scheduler than to a prompt chain. The design could be extended with queueing, concurrency limits, per-route budgets, and a learned cost model. The current implementation keeps the policy simple and inspectable: three classes, one confidence gate, a bounded tool loop, and explicit fallbacks.

### 15.3 The harness contract and interoperability

The harness contract is intentionally minimal: command, prompt, NDJSON, cwd, timeout, cancellation. This makes it possible to wrap different coding agents without changing the voice loop. The trade-off is that the orchestrator knows little about the harness's internals; it cannot inspect intermediate plans or enforce fine-grained permissions. A richer contract could expose tool-level events, file-change summaries, and approval requests. That is a promising direction for both safety and UX.

### 15.4 Voice versus text

RTA does not argue that voice replaces text. Voice is excellent for intent, steering, interruption, and brief confirmations. Text is better for reviewing diffs, reading long documents, and precise editing. The design uses each modality for what it does best: voice for control and outcome, text/artifact for content. This hybrid view is more realistic than a fully voice-only interface.

### 15.5 Trust and oversight

The system gives the human three control primitives: interrupt, pause, and cancel. These are necessary but not sufficient for trust. A user also needs to know what the agent is doing and whether it touched the right files. The terminal trace and the artifact provide that evidence, but a production system should add a change summary, a diff view, and an approval step for destructive actions. The workspace is currently a context boundary, not a security boundary; stronger isolation is a prerequisite for untrusted tasks.

## 16. Limitations and Future Work

### 16.1 Limitations

- **Platform lock-in.** The implementation depends on macOS `avfoundation`, `say`, and `pynput`. Linux and Windows would require different audio and hotkey layers.
- **FFmpeg dependency.** `ffmpeg` is required for capture; `ffplay` is required for playback unless `--no-playback` is used.
- **Echo.** Open speakers can feed the agent's voice back into the microphone. The system recommends headphones or pausing; it does not perform acoustic echo cancellation.
- **Local barge-in only.** The server is not cancelled; it may finish generating and bill for the interrupted turn.
- **Single harness instance.** The repository demonstrates one harness runner. Multi-harness selection is an interface design, not a deployed scheduler.
- **Workspace is not a sandbox.** Absolute paths and shell commands can reach the host. Running untrusted tasks requires external isolation.
- **Provider-specific real-time protocol.** The event names and delegation semantics are Qwen-specific. Switching to GPT Live or another model requires an adapter.
- **Full-utterance TTS.** Speech is synthesized as a complete file before playback; long results have a higher time-to-first-audio. Streaming TTS is future work.
- **No formal evaluation.** There is no controlled latency, WER, task-success, or user-attention study.
- **Limited observability.** The terminal trace is useful for a developer but is not a metrics or audit system.

### 16.2 Future work

1. **Provider abstraction for real-time voice.** Define a small interface for audio formats, turn events, delegation, and cancellation, then implement adapters for GPT Live and other full-duplex models.
2. **Multi-harness registry and scheduler.** Select among harnesses by task class, cost, or user preference; support sequential and parallel composition; expose a richer progress contract.
3. **Streaming TTS.** Synthesize sentence by sentence and start playback earlier; preserve barge-in and generation-token semantics.
4. **Acoustic echo cancellation and VAD.** Improve open-speaker usability and end-of-turn detection, reducing the fixed 1.0-second settle.
5. **Permissioned sandbox.** Make the workspace a real file/command boundary with explicit approvals for destructive actions.
6. **Routing evaluation.** Build a labeled corpus of voice tasks and measure route accuracy, cost, latency, and escalation rates.
7. **Multimodal context.** Let the agent see the current browser page or screen, so the user can say "fix that spacing" without describing it.
8. **User study.** Measure attention, trust, task time, and error recovery with and without the outcome-centric interface.
9. **Audit and change summaries.** Produce a human-readable diff and a spoken summary of files touched, tests run, and unresolved risks.

## 17. Conclusion

RTA is a system architecture for a real-time agent that treats voice as a control plane, the artifact as shared state, and execution as a set of pluggable engines. The implementation combines a full-duplex voice front-end, a local interruption and session state machine, a selective rewriting gate, a low-latency three-way router, an LLM tool loop, a process-isolated coding harness, and a dedicated speech-output path. It runs on a laptop, points at an arbitrary local directory, edits documents and code in place, and speaks a short result when the work is done.

The central claim is not that any single component is novel. It is that the composition changes the interaction: the human speaks and interrupts, watches the page change, and listens to the outcome, instead of typing prompts and reading a transcript. The demos show the mechanism working on a page build and an in-place architecture edit; the 110 tests pin down the routing, rewriting, deduplication, cancellation, and speech policies; the latency and cost analysis explains where the waits are and why the router exists.

The limitations are real: local barge-in does not cancel server generation, the workspace is not a sandbox, the real-time protocol is provider-specific, and the evaluation is qualitative. These are engineering and research openings rather than reasons to abandon the approach. As full-duplex voice models, low-latency routers, and coding harnesses continue to improve, the composition described here becomes cheaper and more capable. The design question that remains is the important one: how should an agent spend a human's attention? RTA's answer is to spend it on outcomes.

## References

<ol class="references">
<li>Y. Chu, J. Xu, X. Zhou, Q. Yang, S. Zhang, Z. Yan, C. Zhou, and J. Zhou, "Qwen-Audio: Advancing Universal Audio Understanding via Unified Large-Scale Audio-Language Models," arXiv:2311.07919, 2023.</li>
<li>Y. Chu, J. Xu, Q. Yang, H. Wei, X. Wei, Z. Guo, Y. Leng, Y. Lv, J. He, J. Lin, C. Zhou, and J. Zhou, "Qwen2-Audio Technical Report," arXiv:2407.10759, 2024.</li>
<li>A. Défossez, L. Mazaré, M. Orsini, A. Royer, P. Pérez, H. Jégou, E. Grave, and N. Zeghidour, "Moshi: a speech-text foundation model for real-time dialogue," arXiv:2410.00037, 2024.</li>
<li>OpenAI, "GPT-4o System Card," arXiv:2410.21276, 2024.</li>
<li>S. Yao, J. Zhao, D. Yu, N. Du, I. Shafran, K. Narasimhan, and Y. Cao, "ReAct: Synergizing Reasoning and Acting in Language Models," ICLR, 2023. arXiv:2210.03629.</li>
<li>T. Schick, J. Dwivedi-Yu, R. Dessì, R. Raileanu, M. Lomeli, L. Zettlemoyer, N. Cancedda, and T. Scialom, "Toolformer: Language Models Can Teach Themselves to Use Tools," NeurIPS, 2023. arXiv:2302.04761.</li>
<li>DeepSeek-AI, "DeepSeek-V3 Technical Report," arXiv:2412.19437, 2024.</li>
<li>A. Radford, J. W. Kim, T. Xu, G. Brockman, C. McLeavey, and I. Sutskever, "Robust Speech Recognition via Large-Scale Weak Supervision," ICML, 2023. arXiv:2212.04356.</li>
<li>I. Fette and A. Melnikov, "The WebSocket Protocol," RFC 6455, IETF, 2011.</li>
<li>FFmpeg Project, "FFmpeg Documentation," <a href="https://ffmpeg.org/documentation.html">https://ffmpeg.org/documentation.html</a>.</li>
<li>Anthropic, "Building Effective Agents," 2024, <a href="https://www.anthropic.com/engineering/building-effective-agents">https://www.anthropic.com/engineering/building-effective-agents</a>.</li>
<li>OpenAI, "Realtime API," <a href="https://platform.openai.com/docs/guides/realtime">https://platform.openai.com/docs/guides/realtime</a>.</li>
</ol>

<div class="pagebreak"></div>

## Appendix A. Protocol Examples

### A.1 Session update

```json
{
  "type": "session.update",
  "event_id": "8f0c...",
  "session": {
    "model": "qwen-audio-4.0-realtime-preview",
    "modalities": ["text", "audio"],
    "turn_detection": {"type": "duplex"},
    "delegation": {"type": "client"},
    "voice": "qingyou",
    "instructions": "<front instructions>"
  }
}
```

### A.2 Audio frame

```json
{
  "type": "session.input_audio.append",
  "event_id": "a12e...",
  "audio": "<base64 of 640 bytes>"
}
```

### A.3 Delegation event (abridged)

```json
{
  "type": "session.delegation.created",
  "event_id": "evt_123",
  "delegation_id": "dlg_456",
  "summary": "Change the default plan to Pro",
  "arguments": "{\"request\":\"change the default plan to Pro\"}",
  "context": {
    "messages": [
      {"role": "user", "content": "change the default plan to Pro"}
    ]
  }
}
```

### A.4 Harness NDJSON

```text
{"type":"status","phase":"turn_start"}
{"type":"status","phase":"step_start","step":1}
{"type":"text","text":"Reading index.html. "}
{"type":"text","text":"Updating the plan label. "}
{"type":"final","text":"Changed the default plan to Pro in index.html and verified the dev server reload."}
```

### A.5 Commentary

```json
{
  "type": "session.commentary.append",
  "event_id": "c90a...",
  "delegation_id": "dlg_456",
  "content": "Changed the default plan to Pro."
}
```

## Appendix B. Parameters

Most boolean options use `argparse.BooleanOptionalAction`; the corresponding `--no-...` form is accepted (for example, `--no-barge-in`, `--no-harness-enabled`, and `--no-rewrite`).

<div class="table-caption"><b>Table 17.</b> Command-line parameters and defaults.</div>

| Parameter | Default | Meaning |
| --- | --- | --- |
| `<workspace>` | required | Working directory for files, commands, and harness |
| `--check` | off | Check dependencies, keys, endpoints, and pings, then exit |
| `--route TEXT` | none | Run one route without audio |
| `--json` | off | Emit `--route` result as JSON |
| `--replay PCM` | none | Replay 16 kHz PCM instead of microphone |
| `--verbose` | off | Print all server events |
| `--voice` | `qingyou` | Foreground voice |
| `--instructions` | built-in | Foreground model instructions |
| `--mic` | `:default` | ffmpeg avfoundation input device |
| `--workspace-id` | env / empty | Aliyun workspace-specific endpoint |
| `--region` | `cn-beijing` | Aliyun region |
| `--url` | env / empty | Full WebSocket URL (without `model=`) |
| `--live-model` | `qwen-audio-3.1-live` | Service entry model in the URL |
| `--front-model` | `qwen-audio-4.0-realtime-preview` | Foreground model in `session.model` |
| `--key-file` | none | Aliyun/Qwen API key file |
| `--base-url` | none | Override decision/compatible-mode base URL |
| `--decision-model` | `decision-model` | Structured decision model |
| `--deepseek-model` | `deepseek-flash` | Execute model |
| `--deepseek-key-file` | none | DeepSeek API key file |
| `--deepseek-base-url` | `https://api.deepseek.com` | OpenAI-compatible execute base URL |
| `--deepseek-timeout` | 120 s | Execute request timeout |
| `--tool-steps` | 50 | Maximum tool-loop iterations |
| `--escalate-to-harness` | on | Escalate after tool-loop exhaustion |
| `--enable-thinking` | off | Enable DeepSeek/Qwen thinking (adds latency) |
| `--decision-timeout` | 30 s | Decision endpoint timeout |
| `--rewrite` | on | Enable selective rewriting |
| `--rewrite-model` | `qwen3.7-flash` | Rewrite model |
| `--rewrite-temperature` | 0.2 | Rewrite temperature |
| `--rewrite-max-tokens` | 256 | Rewrite output limit |
| `--rewrite-timeout` | 30 s | Rewrite call timeout |
| `--rewrite-threshold` | 0.8 | Minimum `P(rewrite)` to rewrite |
| `--history-turns` | 6 | Turns kept for context |
| `--speech-limit` | 600 | Maximum spoken characters |
| `--input-settle` | 1.0 s | Quiet time after delegation |
| `--announce` | on | Speak a notice before execution |
| `--tools` | on | Enable local tools for `execute_with_llm` |
| `--command-tool` | on | Enable `run_command` |
| `--command-timeout` | 20 s | Default `run_command` timeout (max 120 s) |
| `--harness-enabled` | on | Enable the harness route |
| `--harness-min-confidence` | 0.5 | Minimum confidence to keep a harness route |
| `--harness-cmd` | `dsh --profile headless` | Harness command |
| `--harness-timeout` | 600 s | Harness process timeout |
| `--harness-json` | on | Append `--json` and parse NDJSON |
| `--summarize-harness` | on | Summarize long harness results |
| `--barge-in` | on | Enable local barge-in |
| `--barge-threshold` | 0.12 | RMS threshold for interruption |
| `--no-hotkey` | off | Disable the global `R+T` hotkey |
| `--no-playback` | off | Print only; no audio playback |
| `--tts` | `qwen` | `qwen`, `say`, or `off` |
| `--tts-model` | `qwen3-tts-flash` | Qwen TTS model |
| `--tts-voice` | `Cherry` | Qwen TTS voice |
| `--tts-url` | none | Override TTS endpoint |
| `--tts-timeout` | 45 s | TTS synthesis/playback timeout |
| `--say-voice` | `Tingting` | macOS `say` fallback voice |
| `--max-workers` | 2 | Worker threads |
| `--idempotency-window` | 6.0 s | Duplicate-result reuse window |
## Appendix C. Prompt Translations

The production prompts are written in Chinese. The following are English translations intended to convey their content; identifiers and names are unchanged.

### C.1 Foreground voice instructions

> You are the foreground of the RT real-time voice assistant. Your job is to listen to the user. Simple chit-chat can be answered directly; requests that need backend work should be handed to the application.
>
> Rules:
> 1. For simple greetings, pleasantries, thanks, and self-introductions, answer briefly and do not delegate.
> 2. For time/date, queries, analysis, translation, writing, operations, file reads/writes, and code changes, you must delegate to the application; do not answer them yourself.
> 3. Before delegating, say one sentence explaining that you are handling it; after delegating, stay quiet and wait for the application's result.
> 4. The application will speak the result; do not repeat it. Do not delegate the same task again at the end of the turn.
> 5. If the user says "cancel" or "stop," delegate that as well.

### C.2 Routing instructions

> You are the agent's task router. Read the user input and choose the best of three options. Decision order: if the request needs neither a model nor tools, choose direct_reply; otherwise, for requests that need a model (conversation, explanation, translation, writing, summarization, analysis, file reads/writes, commands/tests, focused code edits), choose execute_with_llm; choose execute_with_harness only for creating complex new modules/multi-module projects from scratch, creating a complete CLI and tests, or explicitly complex, cross-file, multi-round planning and verification tasks that are expected to exceed 50 tool calls. If the user explicitly says "use harness / use dsh / hand it to the execution agent," choose execute_with_harness. Prefer the lighter path; do not upgrade to harness merely because the input is long, complex-sounding, or important.

The three criteria blocks add examples and exclusions. In particular, the harness criterion excludes ordinary single-file edits, adding one function, configuration changes, fixing a clear bug, and ordinary Q&A.

### C.3 Rewrite instructions

> Decide whether the user's speech transcript needs to be rewritten into a clearer, intent-explicit prompt before it is sent to the downstream model. Rewrite when the transcript is highly colloquial, full of fillers/repetition, referentially unclear, structurally disorganized, or jumps between information in a way that would cause the downstream model to misunderstand or miss constraints. Do not rewrite when it is already clear, concise, and explicit, or when it is a simple question/short instruction. Prefer under-rewriting; only judge "needs rewrite" when it is clearly necessary.

### C.4 Rewrite system prompt (abridged translation)

1. Only reorganize expression; preserve the speaker's person and viewpoint. Do not turn the utterance into a third-person summary or a task decomposition.
2. Preserve every intent, constraint, time, place, quantity, object, deliverable, deadline, and format requirement, as well as the purpose/background. Do not add requirements or preferences the user did not state, and do not answer questions in the input.
3. Remove only fillers, verbal tics, repetition, greetings, tangents, and meta-phrases such as "please help me" or "as an AI." Resolve obvious references.
4. Every requirement must appear in the output; do not merge or omit. A short paragraph is acceptable when there is a lot of information. Keep questions as questions.
5. Output only the rewritten prompt: no explanation, prefix, suffix, quotes, Markdown fences, or bullet lists unless the original is a multi-step task.

### C.5 Execute system prompt

> You are the backend execution model of the RT voice assistant. You can converse, explain, reason, translate, write, and summarize, and you can read, create, and modify local files, run commands, and run tests. For conversation, explanation, translation, or writing, answer directly in concise spoken Chinese, usually no more than three sentences unless the user asks for detail; no tools are needed. For code changes: read the relevant file first; prefer edit_file for precise minimal changes; use write_file only for new files or full rewrites; run relevant tests or commands after editing. In the final answer, state the conclusion or what changed and the verification result in concise Chinese; do not paste large code blocks, Markdown headings, or tables.

### C.6 Harness summary prompt

> Compress the following execution result into one Chinese conclusion suitable for speech, at most 80 characters. Keep the key conclusion; file names, paths, and numbers must match the original exactly; do not rewrite or merge them. Do not read code, logs, or Markdown.

## Appendix D. Algorithms

### D.1 Barge-in and re-arming

<div class="algorithm">
<div class="alg-title"><b>Algorithm 3.</b> Local barge-in and re-arming.</div>
<pre>on each microphone frame f while (player.speaking or tts.speaking):
    if RMS(f) &gt; 0.12:
        loud_frames += 1
        if loud_frames &gt;= 4:
            player.stop(); tts.stop()
            muted = true; user_turn = false
            loud_frames = 0
            return
    else:
        loud_frames = 0

on each output audio/transcript delta:
    if muted:
        if pending_tasks == 0 and not tts.speaking()
           and user_turn and (now - last_output &gt;= 0.8):
            muted = false
    if muted: drop delta
    else: play/print delta</pre>
</div>

### D.2 Deduplication

<div class="algorithm">
<div class="alg-title"><b>Algorithm 4.</b> Delegation deduplication.</div>
<pre>key = normalize(text)
if active[key] exists:
    active[key].add_delegation(id)
    return active[key]
if recent[key] exists and now - recent[key].time &lt; 6 s:
    if delegation.synthetic: replay spoken result
    else: ignore silently
    return None
task = new Task(key, text)
active[key] = task
submit to worker pool</pre>
</div>

## Appendix E. Reproducibility and Media

### E.1 Test command

```bash
cd rt-developer
python3 -m unittest discover -s tests -v
```

Expected: 110 tests, all passing, in under one second on a current laptop.

### E.2 Live demo

```bash
cd rt-developer
python3 -m pip install -r requirements.txt
brew install ffmpeg
export ALIYUN_API_KEY=sk-...
export DEEPSEEK_API_KEY=sk-...
python3 rt_agent.py /path/to/your/project
```

### E.3 Media inventory

<div class="table-caption"><b>Table 18.</b> Demo and media inventory.</div>

| Item | Path | Notes |
| --- | --- | --- |
| 30-second page build | `videos/rt_agent_develop_website_30s.mp4` | 1280×726, H.264/AAC, 30.1 s |
| 30-second GIF preview | `videos/rt_agent_develop_website_30s.gif` | 880×499, silent, downscaled |
| Two-minute architecture edit | `videos/rtagent_update_architecture.mp4` | 1920×1088, 30 fps, 116.2 s |
| Final architecture page | `demo/ai_infra_architecture/index.html` | Single-file interactive page |
| Exported architecture image | `demo/ai_infra_architecture/ai-infra-architecture.png` | 3200×2030 |
| Accompanying technical article | `blog/rta-real-time-agent.md` | Chinese, includes videos and figures |

### E.4 Code availability

The implementation, tests, demos, and accompanying article are at <a href="https://github.com/tobegit3hub/rt-agent">https://github.com/tobegit3hub/rt-agent</a>. The paper's figures are derived from the repository's screen recordings and the exported architecture image. The unit tests are self-contained and require no API keys.

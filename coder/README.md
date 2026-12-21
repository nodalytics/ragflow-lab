# Coding models on the lab

Coding models for opencode and other agents run on the lab's RTX 4090. They are served by llama.cpp's server
(Ollama until 2026-12-21), two people at once, each with a 163,840-token context. It speaks OpenAI's chat API with tool calls, so agents can edit files and run commands through them. It also speaks Anthropic's
Messages API. They run at **https://coder.stbfarm.org/v1**, and every request needs an API key. They are set up,
deployed and checked the same way as RAGFlow, by the same CI/CD ([../README.md](../README.md)).

| Model name | What it is | Context | Speed on the 4090 |
|---|---|---|---|
| `qwen3.8-abliterated:27b` (**the only model**, always loaded) | Qwen3.8 27B with its refusals removed (huihui-ai's abliterated GGUF, 4-bit, 16.6 GB) | 163,840 per person | 46 tok/s, 50 with thinking |

Since 2026-12-21 it is the only model served: the stock `qwen3.8:27b` was removed, so no request swaps the loaded
model out. The stock model was faster (67 tok/s, 109 with thinking; a median 220 s a hard coding task against 530 s,
both solving 7 of 10), which is the cost of that choice. It calls tools, reads images, and thinks before it answers. Thinking can be turned off per request with
`"chat_template_kwargs": {"enable_thinking": false}`; Ollama's levels (`low`, `medium`, `xhigh`) are gone, and
llama.cpp ignores `reasoning_effort` for this model (tested 2026-12-21).

| File | What it does |
|---|---|
| `coder.sh` | Runs on the lab: `up`, `status`, `down`, `purge`, `key add/list/rm`, `check` |
| `nginx/coder.stbfarm.org.conf` | The public site: Cloudflare only, a key on every request, only the `/v1/` APIs |

## Run it

From the repo root, on your machine:

```sh
./lab.sh coder status          # container, GPU, loaded and downloaded models, API health
./lab.sh coder key add NAME    # an API key for one person or tool; printed once
./lab.sh coder key list        # who has a key (the names only)
./lab.sh coder key rm NAME
./lab.sh coder up              # by hand; CD does this on every deploy
./lab.sh coder down            # stop it, which frees the 4090 (the downloaded models stay)
./lab.sh tunnel                # also forwards http://127.0.0.1:11435/v1, with no key needed
```

**Keys:**
- They live only on the lab, in `~/coder/api-keys` (mode 600).
- nginx reads them from `/etc/nginx/coder-keys.map`, so after adding or removing a key, run once on the lab:
  `sudo sh ~/ragflow-lab/deploy/install.sh`. The CD log reminds you when the keys are newer than nginx's copy.
- Give each person their own key, so one can be removed without affecting the others.

**First time:**
1. A proxied DNS record for `coder.stbfarm.org` in Cloudflare, pointing at the lab (done 2026-11-23).
2. `./lab.sh coder key add <you>`.
3. `sudo sh ~/ragflow-lab/deploy/install.sh` on the lab.

## Connect opencode

### 1. Get a key

From this repo, on a machine with lab access (one key per person):

```sh
./lab.sh coder key add <name>     # prints the key once: pass it on privately
```

Then, on the lab, let nginx accept it: `sudo sh ~/ragflow-lab/deploy/install.sh`.

### 2. Save the key on your computer

Readable only by you, and never in a repo:

```sh
mkdir -p ~/.config/opencode
printf '%s\n' 'sk-lab-...' > ~/.config/opencode/lab-coder.key
chmod 600 ~/.config/opencode/lab-coder.key
```

### 3. Add the lab to opencode

Merge this into `~/.config/opencode/opencode.json`, keeping any providers already there. opencode reads the key from
the file (`{file:...}`).

```json
{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "lab": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Lab",
      "options": {
        "baseURL": "https://coder.stbfarm.org/v1",
        "apiKey": "{file:~/.config/opencode/lab-coder.key}"
      },
      "models": {
        "qwen3.8-abliterated:27b": {
          "name": "Qwen3.8 27B abliterated (lab 4090)",
          "tool_call": true,
          "reasoning": true,
          "limit": { "context": 163840, "output": 16384 }
        }
      }
    }
  }
}
```

To make the lab model opencode's default, add `"model": "lab/qwen3.8-abliterated:27b"` at the top level. A config
that still lists `qwen3.8:27b` gets an error for it: that model is no longer served. If you would rather keep the
key in an environment variable, use `"apiKey": "{env:LAB_CODER_KEY}"` and `export LAB_CODER_KEY=sk-lab-...` in your
shell profile.

### 4. Check and use it

```sh
opencode models lab        # lists lab/qwen3.8-abliterated:27b
cd ~/some/project
opencode                   # uses the default; /models switches
opencode run -m lab/qwen3.8-abliterated:27b "explain what this repo does"     # one-off, without the interface
```

The uncensored model is the only one since 2026-12-21 (the stock model was the default from 2026-11-23 to then).

Tested on 2026-11-23: through opencode, the lab model read a file with a bug, fixed it with a tool call, and
explained the fix.

### Good to know

- **Two requests at once,** each with a 163,840-token context (98,304 until 2026-12-21). A third waits for a free slot. Ollama, which
  served the coder until 2026-12-21, could serve only one: it logs "model architecture does not currently support
  parallel requests" for the Qwen 3.8 models' hybrid architecture (`qwen35`). llama.cpp serves them in parallel: two
  test requests ran side by side in 18.0 s, against 24.8 s when the second had to wait (measured on the 3090).
- **Errors:**
  - `401`: the key is missing or wrong, or the sudo install was not run after the key was made.
  - `404`: the URL is not under `/v1/`.
  - Nothing at all: check `./lab.sh coder status`.
- **Removing someone:** `./lab.sh coder key rm <name>`, then the sudo install on the lab.

## Other tools

The same three values work everywhere: base URL `https://coder.stbfarm.org/v1`, your key, and a model name from the
table above.

- **VS Code, Continue** (`~/.continue/config.yaml`):
  ```yaml
  models:
    - name: Qwen3.8 27B abliterated (lab)
      provider: openai
      model: qwen3.8-abliterated:27b
      apiBase: https://coder.stbfarm.org/v1
      apiKey: ${{ secrets.LAB_CODER_KEY }}
      roles: [chat, edit, apply]
      capabilities: [tool_use]
  ```
- **VS Code, Cline and Roo Code:** API provider "OpenAI Compatible", with the base URL, the key and the model name.
- **Claude Code** works through the Anthropic Messages API (text, thinking and tool use, checked 2026-12-21):
  ```sh
  ANTHROPIC_BASE_URL=https://coder.stbfarm.org ANTHROPIC_AUTH_TOKEN=$LAB_CODER_KEY claude --model qwen3.8-abliterated:27b
  ```
- **Any OpenAI client:**
  ```sh
  curl https://coder.stbfarm.org/v1/chat/completions -H "Authorization: Bearer $LAB_CODER_KEY" \
    -H 'Content-Type: application/json' \
    -d '{"model":"qwen3.8-abliterated:27b","messages":[{"role":"user","content":"Write a Python function that reverses a list."}]}'
  ```

## The uncensored model

`qwen3.8-abliterated:27b` is Qwen3.8 27B with "abliteration" applied: the direction in its activations that
produces refusals is removed from the weights. It no longer declines requests the stock model refuses, such as some
security, exploit or red-team code. It is not smarter.

- **Source:**
  - [huihui-ai/Huihui-Qwen3.8-27B-abliterated-GGUF](https://huggingface.co/huihui-ai/Huihui-Qwen3.8-27B-abliterated-GGUF),
    the most downloaded abliterated Qwen3.8 (4.5 million downloads; published 2026-08-16, two days after the model).
  - The file is the dynamic 4-bit `Q4_K_M` (16.6 GB). Ollama refuses the plain `Q4_K` tag.
- **Measured on the 4090, 2026-11-23:**
  - fully on the GPU at a 98k context (19 GB);
  - correct tool call;
  - but slower than the stock model: 46 against 67 tok/s, and 50 against 109 with thinking.
- **The only model since 2026-12-21.** The coding comparison of 2026-11-23 had it solve the same 7 of 10 hard tasks
  as the stock model at well under half the speed; the stock model was removed anyway, so that nothing swaps the
  loaded model out.
- **Responsibility:** the model will write what it is asked, including insecure or harmful code. Whoever uses it is
  responsible for what they do with the output, under the law and the licences involved. Qwen3.8 and the
  abliterated weights are Apache 2.0.

## How the models were chosen (2026-11-23)

1. The first choice was **Qwen3-Coder 30B-A3B** (July 2025): 18.6 GB, a mixture of experts with 3.3B active, made
   for agentic coding.
2. A check for newer models found **Qwen3.8 27B** (August 2026) in Ollama's library. Its official model card
   ([Qwen/Qwen3.8-27B](https://huggingface.co/Qwen/Qwen3.8-27B)) reports, with the Claude Code harness:
   - SWE-bench Pro 61.7, against Qwen3.6-27B's 53.5 and Opus 4.6 Max's 53.4;
   - Terminal Bench 2.1: 73.0;
   - LiveCodeBench v6: 90.3.

   Qwen3-Coder 30B has no SWE-bench Pro score; on the easier SWE-bench Verified it reads about 51 in third-party
   runs. The other candidates found were devstral-small-2 (15.2 GB), glm-4.7-flash (19.0 GB) and laguna-xs-2.1
   (20.3 GB).
3. **Both were measured on the 4090**, each at a 65k context:

   | | Memory | Speed | Tool call |
   |---|---|---|---|
   | Qwen3-Coder 30B | 22 GB | 160 tok/s | correct |
   | Qwen3.8 27B | 17 GB | 67 tok/s, 109 with thinking | correct |

   Qwen3.8 was chosen: much stronger on agentic coding, and fast enough. Qwen3-Coder was removed.
4. **Context:**
   - 131,072 tokens spilled 12% of the model onto the CPU.
   - **98,304** fits fully on the GPU, using 22 GB of the 4090's 24.5 GB.
   - `up --wait` fails if a model does not fit fully, so a bad setting is caught.

Scores move fast: check again when a new model family appears, then measure it on the 4090 the same way before
switching.

## How it is set up

- **The container:**
  - `coder-llama`, image `ghcr.io/ggml-org/llama.cpp:server-cuda-b12627` (pinned: change `CODER_IMAGE` to move),
    restarted by Docker if it stops.
  - Only the RTX 4090 is visible inside, chosen by its name and fixed by its UUID.
  - **No network** (`--network none`): llama.cpp downloads any image URL a request names, so with a network any key
    could make the lab fetch its private addresses. Images must be sent inline (base64 `data:` URLs, as opencode and
    Claude Code do); a URL gets `400 cannot resolve host`. Checked 2026-12-21.
  - It serves on a Unix socket, `~/coder/run/coder-llama.sock`. `coder-llama-port` (socat, pinned by digest) publishes
    that on 127.0.0.1:11435, Ollama's old port, so nginx did not change.
  - The model files are in `~/coder/gguf`, read-only inside: the model (16.6 GB) and its vision projector (0.9 GB),
    each checked against Hugging Face's sha256. Ollama's old store, `~/coder/models`, stays until `coder.sh purge`.
- **Memory:**
  - Two slots of 163,840 tokens each, reserved at start, so memory does not grow under load: about 23.8 of the
    card's 24.5 GB with vision. Three slots do not fit.
  - Flash attention and a 4-bit KV cache (`CODER_CACHE=q4_0`); `-t 4` CPU threads, since the GPU does the work.
  - See "Context size" below for how 163,840 was chosen.
- **Sharing the lab:**
  - The research pipeline only takes a GPU with under 2 GB in use, so it leaves the 4090 alone while a model is
    loaded, and keeps the RTX PRO 6000 and the 3090.
  - `./lab.sh coder down` gives the 4090 back to training.
- **The public site:**
  - Only `/v1/` is served: chat completions, completions, models, embeddings, responses, and Anthropic's messages.
  - Nothing else is reachable from outside: llama.cpp's `/health`, `/slots` and `/metrics` stay on the lab.
  - Requests are limited to 5 a second per key, with bursts of 40.
- **Changing the model:**
  - Edit the defaults at the top of `coder.sh` (`CODER_MODEL` as `NAME=REPO/FILE.gguf` on Hugging Face,
    `CODER_MMPROJ`, `CODER_CONTEXT`, `CODER_PARALLEL`, `CODER_GPU`) and push.
  - CD downloads the file, checks its sha256, and refuses to start a download with under 25 GB of disk free. Remove
    old files from `~/coder/gguf` by hand.
  - `CODER_NAME=coder-test CODER_GPU=3090 CODER_PORT=11452 coder.sh up --wait` runs a second copy on another card,
    to try a change without touching the live one.

## Disk space on the lab (2026-11-23)

The lab disk was 99% full, with 17 GB free. To make room, these were deleted, all chosen by the owner:
- The uv cache was pruned (2.5 GB) and the pip cache purged.
- In poker-analysis `research/blueprint`, the early heads-up runs `run3` to `run7`, `runvec` and their `slum_` and
  `frozen_` copies were removed (about 19 GB). `run2` was kept, since scripts still default to it.
- Two Ollama models retired in poker-analysis `research/AGENTS.md`, `wizard-vicuna-uncensored:13b` and
  `Tiger-Gemma-9B`, were removed. The 5 GB of Tiger-Gemma weights stay, shared with `tiger-gemma-tools:9b`.

After the two coding models (34 GB), about 15 GB is free. Elasticsearch, inside RAGFlow, stops accepting documents
below 5 GB free.

## Context size (measured 2026-12-21)

The limit is the card's memory, not the model: Qwen3.8 27B reads 262,144 tokens. The model and vision projector take
about 17.5 GB, leaving about 7 GB for the context cache, which costs about 35 KB a token at `q8_0` and 17.6 KB at
`q4_0` (measured: two slots of 262k at `q4_0` asked for 9.2 GB). Each was started on the idle 3090, which has the
same 24 GB as the 4090, with llama.cpp b12627 and vision on:

| Setup | Fits? | Memory |
|---|---|---|
| 2 × 98,304, `q8_0` (before 2026-12-21) | yes | 24.0 GB |
| **2 × 163,840, `q4_0` (now)** | **yes** | **23.8 GB** |
| 2 × 180,224 or 196,608, `q4_0` | no, not even without vision or with `-ub 256` | |
| 2 × 262,144, `q4_0` | no: the cache alone is 9.2 GB | |
| 1 × 262,144, `q4_0` (the model's full context, one person at a time) | yes | 22.4 GB |

**The 4-bit cache cost nothing measurable.** Five codes were hidden at depths 5% to 95% of a 160,965-token prompt
(`~/scratch/kbench/needle.py` on the lab):

| Cache | Recall | Reading | Writing |
|---|---|---|---|
| `q4_0`, 2 × 163,840 | 5 of 5 | 733 tok/s | 20.0 tok/s |
| `q8_0`, 1 × 196,608 | 5 of 5 | 712 tok/s | 20.0 tok/s |

One recall test is not proof: some loss far back in long real conversations is possible. Set `CODER_CACHE=q8_0` and
`CODER_CONTEXT=98304` to go back. A prompt that long takes nearly 4 minutes before the first word on the 3090 (the
4090 is somewhat quicker), so a full context is slow whatever the cache. The full 262k for two people would need the
RTX PRO 6000 (the research GPU) or a split over two cards.

"""Measures generation speed with and without the draft head: just bench-draft

llama-bench cannot use a draft head, so this starts llama-server and sends it the same prompts both ways. How many guesses
are right depends on the text, and with it the speed: more seeds give a steadier average. Stop `just serve` first, both
need the GPU.
"""
import argparse
import json
import random
import shlex
import socket
import statistics
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

CODE = (Path(__file__).parent / "convert_neutrino2_to_gguf.py").read_text()
# kind of text, reasoning effort, prompt
PROMPTS = [
    ("prose", "none", "Explain in a few paragraphs how a bicycle stays upright."),
    ("reasoning", "medium", "A train leaves at 9:40 and arrives at 13:05 after two stops of 7 minutes. The distance is 287 km. "
                            "What was its average speed while moving?"),
    ("writing code", "none", "Write a Python class for an LRU cache with a time limit per entry, with docstrings, and a few unit tests."),
    ("editing code", "none", "Add type hints to the functions in this code and output only the changed code:\n\n" + CODE[3000:7000]),
    ("code review", "medium", "Find problems in this code:\n\n" + CODE[7000:12000]),
]
TEMPERATURES = {0.6: "Chat settings (temperature 0.6)", 0.4: "Agent settings (temperature 0.4)"}


def long_prompt():
    """33,000 tokens of random words, with facts to find in them."""
    rng = random.Random(5)
    words = "river stone market window garden letter engine winter paper bridge silver forest candle harbor music".split()
    lines = [" ".join(rng.choice(words) for _ in range(14)).capitalize() + "." for _ in range(1900)]
    for i, city in enumerate(["Oslo", "Lima", "Cairo", "Perth", "Quito", "Tunis", "Hanoi", "Turin"]):
        lines.insert(int(len(lines)*(i + 0.5)/8), f"The access code for {city} is {rng.randint(10000, 99999)}.")
    return "\n".join(lines) + '\n\nList the access code for every city mentioned in the text above, one per line as "city: code".'


class Server:
    def __init__(self, args):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.url = f"http://127.0.0.1:{s.getsockname()[1]}"
        self.log = tempfile.TemporaryFile("w+", errors="replace")
        self.process = subprocess.Popen(["llama-server", *args, "--host", "127.0.0.1", "--port", self.url.rsplit(":", 1)[1]],
                                        stdout=self.log, stderr=subprocess.STDOUT)

    def __enter__(self):
        for _ in range(600):
            if self.process.poll() is not None:
                self.log.seek(0)
                raise SystemExit("llama-server stopped:\n" + "".join(self.log.readlines()[-15:]))
            try:
                urllib.request.urlopen(self.url + "/health", timeout=5)
                return self
            except (urllib.error.URLError, OSError):
                time.sleep(0.5)
        self.__exit__()
        raise SystemExit("llama-server does not answer")

    def __exit__(self, *_):
        self.process.terminate()
        self.process.wait()

    def generate(self, prompt, tokens, temperature, seed=1, effort="medium"):
        """Returns the number of tokens written and the milliseconds that took."""
        body = {"messages": [{"role": "user", "content": prompt}], "max_tokens": tokens, "temperature": temperature,
                "seed": seed, "chat_template_kwargs": {"reasoning_effort": effort}}
        request = urllib.request.Request(self.url + "/v1/chat/completions", json.dumps(body).encode(), {"Content-Type": "application/json"})
        timings = json.load(urllib.request.urlopen(request, timeout=900))["timings"]
        return timings["predicted_n"], timings["predicted_ms"]


def speed(runs):
    return 1000*sum(n for n, _ in runs)/sum(ms for _, ms in runs)


def measure(args, seeds, long):
    """Returns the speed per row of the table, its standard error, and the speed per kind of text."""
    rows, errors, kinds = {}, {}, {name: [] for name, _, _ in PROMPTS}
    with Server(args) as server:
        server.generate(PROMPTS[0][2], 8, 0)
        for temperature, row in TEMPERATURES.items():
            per_seed = []
            for seed in range(1, seeds + 1):
                runs = [server.generate(prompt, 220, temperature, seed, effort) for _, effort, prompt in PROMPTS]
                for (name, _, _), run in zip(PROMPTS, runs):
                    kinds[name].append(run)
                per_seed.append(runs)
                print(f"  temperature {temperature}, seed {seed}: {speed(runs):.0f} tok/s", flush=True)
            rows[row] = speed([run for runs in per_seed for run in runs])
            errors[row] = statistics.stdev(map(speed, per_seed))/seeds**0.5 if seeds > 1 else 0
        if long:
            row = "After a prompt of 33,000 tokens"
            rows[row], errors[row] = speed([server.generate(long_prompt(), 1200, 0)]), 0
            print(f"  long prompt: {rows[row]:.0f} tok/s", flush=True)
    return rows, errors, {name: speed(runs) for name, runs in kinds.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--seeds", type=int, default=3, help="answers per prompt and temperature with the draft head (default 3)")
    parser.add_argument("--long", action="store_true", help="also measure after a prompt of 33,000 tokens, which takes a minute")
    parser.add_argument("--drafting", required=True, help="llama-server's arguments for the draft head")
    parser.add_argument("server", nargs="+", help="llama-server's other arguments")
    args = parser.parse_args()
    if args.seeds < 1:
        parser.error("--seeds has to be at least 1")
    if not args.drafting.strip():
        parser.error("no draft head: run `just download` and `just convert-draft`, and do not set DRAFT=0")

    print("without the draft head", flush=True)
    without, _, kinds_without = measure(args.server, 1, args.long)  # does not depend on the text, so one seed is enough
    print("with the draft head", flush=True)
    with_, errors, kinds_with = measure(args.server + shlex.split(args.drafting), args.seeds, args.long)

    print("\n| Generation in tok/s, packed model | without | with |\n|---|---|---|")
    for row in without:
        print(f"| {row} | {without[row]:.0f} | {with_[row]:.0f}{f' ± {errors[row]:.0f}' if errors[row] else ''} |")
    print("\n| By kind of text, both temperatures | without | with |\n|---|---|---|")
    for name in kinds_without:
        print(f"| {name} | {kinds_without[name]:.0f} | {kinds_with[name]:.0f} |")


if __name__ == "__main__":
    main()

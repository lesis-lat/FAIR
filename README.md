# FAIR - Fake Account Interaction Recognition (Perl)

FAIR is a Perl tool to detect potentially fake Instagram profiles based on interaction graphs and heuristic analysis.

## Features

- Uses Apify API to scrape public Instagram data
- Builds directed interaction graphs (mentions, tags, comments)
- Computes suspiciousness metrics (entropy, temporal entropy, burstiness, engagement)
- Generates an interactive HTML graph using D3.js
- Supports recursive profile exploration
- Overlays two or more already analyzed profiles to find the accounts and paths that link them
- Uses an FBP-style execution component for the CLI entry flow

## Requirements

- Perl 5.30+
- `keys.env` with one or more Apify API tokens (one per line or `KEY=value` format).
  Copy `keys.env.example` to start; git ignores `keys.env`.

Install dependencies with your preferred CPAN workflow (for example `cpanm --installdeps .`).

## Usage

Run analysis:

```bash
perl fair.pl --username example_user --depth 2 --posts 3
```

Each run saves its graph to `data/graph_<username>.json`, so profiles can be
combined later without new API calls.

Everything a run produces (the API cache `cache.json`, the graphs and the HTML
pages) goes to `data/`, which is created readable by its owner only and is
ignored by git: these files describe real accounts and must not be committed.
Set `FAIR_DATA_DIR` to keep them somewhere else.

Overlay profiles that were already analyzed (no API calls):

```bash
perl fair.pl --username profile_a
perl fair.pl --username profile_b
perl fair.pl --username profile_c
perl fair.pl --overlay profile_a,profile_b,profile_c
```

Or put every saved analysis in one page and pick the profiles there:

```bash
perl fair.pl --overlay all
```

`--overlay all` picks up every `graph_<handle>.json` in `data/`
(overlay outputs are skipped) and writes `data/graph_all-profiles.html`. In the page,
tick or untick profiles: the pairwise paths, shared neighbors and accounts in
common are recomputed from the selected profiles only, and the selection is
remembered by the browser.

Analyze and overlay in one go:

```bash
perl fair.pl --username profile_a --compare-with profile_b --compare-with profile_c
```

Options:

- `--username`: Instagram handle to analyze (required; a leading `@` is ignored, so `@user` and `user` share the same cache and files)
- `--depth`: Number of recursive levels to follow (default: `2`)
- `--posts`: Number of posts to fetch per user (default: `3`)
- `--compare-with`: Another handle to analyze and overlay with `--username` (repeatable)
- `--overlay`: Handle of a saved analysis to overlay (repeatable or comma separated, at least two), or `all` for every saved analysis
- `--no-cache`: Ignore `cache.json` and re-fetch data
- `--profile-ttl-hours` / `--posts-ttl-hours`: Fetch again cached profiles or posts older than this many hours (default: a cached account is always reused)

An account that is already in `cache.json` is never fetched again unless you
ask for it, and several analyses can run at the same time on the same cache:
each one reuses what the others have fetched and none erases the others.
- `--suspicious-calc`: Compute suspicious scores and highlight suspicious nodes

An overlay merges the saved graphs, tags every account with the profiles whose
network contains it, prints the path and shared neighbors for every pair of
profiles plus the accounts that appear in more than one network, and writes a
page such as `data/graph_user_a-vs-user_b.html` (`graph_overlay-<first>-plus-<n>.html`
for more than three profiles).

The page lets you:

- color accounts by profile, risk score or interaction direction; accounts
  shared by several profiles get a ring with the color of each one
- hide or show the network of each profile, or keep only the shared accounts
- click a pair of profiles to highlight the path and shared neighbors between them
- pick any account and trace its path to each analyzed profile
- search (`/`), focus on a neighborhood, collapse clusters, replay the timeline,
  and export PNG, SVG, JSON or CSV

## Demo

Generate a sample graph without API calls:

```bash
perl scripts/demo_graph.pl
```

## Project Structure

```text
.
├── lib/FAIR/
│   ├── API.pm
│   ├── Cache.pm
│   ├── Component/
│   │   ├── Graph/
│   │   │   ├── Connection.pm
│   │   │   ├── Merge.pm
│   │   │   └── Score.pm
│   │   ├── Profile/
│   │   │   ├── Build.pm
│   │   │   └── Report.pm
│   │   └── Visualization/
│   │       └── Render.pm
│   ├── Network/
│   │   ├── Compare.pm
│   │   ├── Help.pm
│   │   ├── Overlay.pm
│   │   ├── Profile.pm
│   │   └── Run.pm
│   ├── Graph.pm
│   ├── Metrics.pm
│   ├── Storage.pm
│   └── Visualization.pm
├── data/              # private analyses, ignored by git
├── fair.pl
├── keys.env.example
├── scripts/demo_graph.pl
├── cpanfile
└── README.md
```

## FBP Entry Layer

The CLI entrypoint is routed through `FAIR::Network::Run`, which dispatches to
network features such as `FAIR::Network::Profile`,
`FAIR::Network::Compare`, and `FAIR::Network::Help`.

Those network packages orchestrate reusable components under
`FAIR::Component::*`, such as graph merge, graph scoring, profile build, and
HTML rendering. This is the current FBP split in the project:

- one package for one feature entrypoint
- one subroutine: `new`
- CLI-style message parsing with `GetOptionsFromArray`
- plain return values instead of direct exits

The existing `FAIR::*` modules remain the internal library layer used by that
component.

## Disclaimer

This tool is intended for educational and research purposes only. Use responsibly and in compliance with Instagram's terms of service.

---

### Documentation

The design of FAIR is described in [docs/](docs/): how the modules are
organised, the flow of a run through them, and what every component receives
and returns.

### Tests

The suite is split by what each test proves, and each layer runs on its own:

```bash
prove -Ilib -Itests/lib -r tests/unit          # one module, in isolation
prove -Ilib -Itests/lib -r tests/integration   # the real modules, together
prove -Ilib -Itests/lib -r tests/e2e           # the program, as a user runs it
```

Coverage is measured with `Devel::Cover`; the unit suite alone exercises every
statement, branch and subroutine in `lib/`:

```bash
cover -delete
HARNESS_PERL_SWITCHES=-MDevel::Cover=-ignore,^tests/,^local/,-select,^lib/ \
  prove -Ilib -Itests/lib -r tests/unit tests/integration tests/e2e
cover -report text
```

Mutation testing changes the source in small ways and reruns the suite, so a
surviving mutant is a change no test objects to:

```bash
perl tests/mutation/run.pl --limit 40
```

The code follows the [LESIS Perl style guide](https://github.com/lesis-lat/perl-style-guide),
enforced by `perltidy` and `Perl::Critic` in continuous integration.


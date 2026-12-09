# FAIR Architecture

FAIR explores the connections around a social media profile, builds a graph of
who interacts with whom, scores how suspicious each account looks, and renders
the result as an interactive page. This document describes how it is put
together.

## Table of Contents

- [Design](#design)
- [Module Organization](#module-organization)
- [Program Flow](#program-flow)
- [The Graph](#the-graph)
- [Scoring](#scoring)
- [Component Reference](#component-reference)
- [Cache](#cache)

## Design

FAIR is layered. `Network` modules read the command line and decide which
components run. `Component` modules each carry out one step and are invoked
with a list of arguments, exactly as if they had their own command line. Below
them sit the libraries that know nothing about invocation: the API client, the
graph, the metrics and the renderer.

That shape is why a component can be run from another component: `Compare`
builds two profiles by handing `Profile::Build` an argument list, the same way
the command line would.

The boundaries are typed. `FAIR::Types` declares the shapes as a
`Type::Library`, and every public subroutine in `lib/` validates its arguments
with a `Type::Params` signature compiled once at load time: the graph
primitives, the API client, the metrics, the handle helpers, the renderers and
the `new` of every component and command. The graph is a plain hash
that every layer touches, so naming its shape is what keeps that hash honest.

## Module Organization

| Module | Role |
| --- | --- |
| `FAIR::Network::Run` | dispatches on the command line |
| `FAIR::Network::Profile` | the single profile run |
| `FAIR::Network::Compare` | analyzes several profiles, then overlays them |
| `FAIR::Network::Overlay` | overlays saved analyses without the API |
| `FAIR::Network::Help` | the usage text |
| `FAIR::Component::Profile::Build` | explores a profile and grows the graph |
| `FAIR::Component::Profile::Report` | reports on what was explored |
| `FAIR::Component::Graph::Score` | computes the suspicion scores |
| `FAIR::Component::Graph::Merge` | overlays N graphs (an interaction seen by several profiles counts once) and tags each node with its source profiles |
| `FAIR::Component::Graph::Connection` | reports paths, shared neighbors and bridge accounts for every pair |
| `FAIR::Component::Visualization::Render` | renders the page |
| `FAIR::API` | the Apify client, with retries |
| `FAIR::Cache` | the graph primitives and the on-disk cache |
| `FAIR::Graph` | the exploration and the scoring |
| `FAIR::Metrics` | entropy, burstiness and the fuzzy memberships |
| `FAIR::Visualization` | fills `Visualization/template.html` with the graph data |
| `FAIR::Types` | the shapes that travel between the layers |
| `FAIR::Handle` | cleans profile handles (`@`, spaces, commas, repeats) and refuses anything else |

## Program Flow

```mermaid
flowchart TD
    CLI[fair.pl] --> RUN[Network::Run::new]
    RUN -->|no arguments or --help| HELP[Network::Help]
    RUN -->|--overlay| OVL[Network::Overlay]
    RUN -->|--compare-with| CMP[Network::Compare]
    RUN -->|otherwise| PROF[Network::Profile]

    PROF --> BUILD[Profile::Build]
    CMP -->|once per profile| BUILD
    CMP --> OVL

    BUILD --> API[FAIR::API]
    API -->|Apify| API
    BUILD --> GRAPH[FAIR::Graph::explore_users]
    GRAPH --> CACHE[(cache.json, graph_user.json)]

    CACHE --> OVL
    OVL --> MERGE[Graph::Merge]
    MERGE --> CONN[Graph::Connection]
    PROF --> SCORE[Graph::Score]
    OVL --> SCORE
    SCORE --> METRICS[FAIR::Metrics]

    SCORE --> RENDER[Visualization::Render]
    CONN --> RENDER
    RENDER --> VIS[FAIR::Visualization::generate_html]
    VIS --> TPL[Visualization/template.html]
    TPL --> HTML[graph_user.html]
```

A single profile run explores, scores and renders, and keeps its graph in
`graph_<user>.json`. An overlay reads two or more of those files, merges them,
tags every account with the profiles whose network contains it, reports the
path and shared neighbors for every pair, and renders the merged result. A
comparison run is a profile run per handle followed by an overlay.

## The Graph

The graph is a plain hash with three keys, and every layer agrees on it:

```perl
{
    directed => 1,
    nodes    => {alice => {full_name => 'Alice', count => 3}},
    edges    => {alice => {bob => {interaction => 'comment'}}},
}
```

`FAIR::Cache` holds the primitives that read and write it. They are ordinary
functions, not methods, and each validates the graph it was handed:

| Reading | Writing |
| --- | --- |
| `graph_nodes`, `graph_edges` | `graph_add_node`, `graph_add_edge` |
| `graph_has_node`, `graph_has_edge` | `graph_merge` |
| `graph_get_node`, `graph_get_edge` | `graph_subgraph`, `graph_copy` |
| `graph_successors`, `graph_predecessors` | |
| `graph_neighbors`, `graph_degree` | |
| `graph_shortest_path`, `graph_shared_neighbors` | |

`SocialGraph` names that shape in `FAIR::Types`, so a caller that hands a
primitive something else is told which argument was wrong.

## Scoring

`FAIR::Graph::compute_suspicious_scores` combines five signals, each mapped
onto the same scale by `FAIR::Metrics`:

| Signal | What it measures |
| --- | --- |
| temporal entropy | how evenly posts fall across the hours of the day |
| burstiness | how much posting clusters rather than spreading out |
| engagement | interactions against follower count |
| username entropy | how random the handle looks |
| name entropy | how random the display name looks |

The weights differ depending on whether the account has posts at all: an
account with no posts is scored on engagement, username and name alone.

`FAIR::Metrics` works in bits. `entropy` is Shannon entropy over the
characters of a string, and `temporal_entropy` is the same measure over the
hour each post was made. They take `Time::Piece` values, not epochs, because
they read the hour from the object; `TimestampList` enforces that at the
boundary.

`transform_burstiness` maps a burstiness value from `[-1, 1]` onto `[1, 0]`:
a perfectly regular series scores one, a maximally bursty one scores zero.

## Component Reference

| Component | Receives | Returns |
| --- | --- | --- |
| `Network::Run::new` | the argument list | exit status |
| `Network::Profile::new` | the argument list | the run report |
| `Network::Compare::new` | the argument list | the comparison report |
| `Network::Help::new` | an empty list | the usage text |
| `Profile::Build::new` | the argument list | nothing; writes the cache and graph |
| `Profile::Report::new` | the argument list | the exploration report |
| `Graph::Score::new` | the argument list | nothing; writes the scores |
| `Graph::Merge::new` | the argument list | nothing; writes the merged graph |
| `Graph::Connection::new` | the argument list | the connection report |
| `Visualization::Render::new` | the argument list | the page path |
| `API::load_api_keys` | a path | the keys |
| `API::fetch_profile` | username, token | the profile payload |
| `API::extract_profile` | the payload | the profile fields |
| `API::fetch_posts` | username, token, limit | the posts |
| `Graph::explore_users` | named arguments | nothing; grows the graph |
| `Graph::update_graph_node` | graph, username, named attributes | nothing |
| `Graph::compute_suspicious_scores` | cache, graph, main user | the scores |
| `Graph::build_connection_report` | graph, two usernames | the report |
| `Visualization::generate_html` | the bundle, main user, named options | the page path |

## Cache

Two files hold what a run learned, and both are plain JSON. They live in the
`data/` directory (or the one named by `FAIR_DATA_DIR`), which `FAIR::Storage`
creates readable by its owner only and git ignores, because they describe real
accounts:

| File | What it holds |
| --- | --- |
| `cache.json` | the profiles and posts fetched from the API |
| `graph_<user>.json` | the graph built from them |

A run reads both before it starts and writes them as it goes, so exploring the
same profile twice does not fetch it twice. A profile already in the cache is
reused however old it is; only `--profile-ttl-hours` and `--posts-ttl-hours`
make entries older than their window be fetched again, and `--no-cache`
fetches everything.

Several runs can share one `cache.json`. Before fetching a profile a run looks
at the file on disk again, so a profile another run has just fetched is reused.
`save_cache` takes a lock (`cache.json.lock`), merges what is in memory with
what is on disk (the newest copy of each profile wins) and replaces the file
atomically, so concurrent runs never erase each other's profiles.

A missing file is not an error. `load_cache` returns an empty cache and
`load_graph` returns a fresh directed graph, so the first run needs no setup.

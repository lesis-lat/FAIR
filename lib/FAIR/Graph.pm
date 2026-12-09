package FAIR::Graph;

use strict;
use warnings;
use Exporter 'import';
use English qw(-no_match_vars);
use Readonly;
use Type::Params    qw(signature);
use Types::Standard qw(ArrayRef Int Maybe Optional Str);

use FAIR::Types qw(
  ApiKeyList CacheData ExploredSet FilePath Flag Hours NodeId PostsLimit
  SocialGraph Username);
use Time::HiRes qw();
use Time::Piece;

use FAIR::API   qw(fetch_profile fetch_posts extract_profile);
use FAIR::Cache qw(
  cache_is_own_write
  load_cache
  save_cache
  save_graph
  graph_has_node
  graph_add_node
  graph_get_node
  graph_has_edge
  graph_add_edge
  graph_get_edge
  graph_nodes
  graph_degree
  graph_shortest_path
  graph_shared_neighbors
);
use FAIR::Metrics
  qw(entropy temporal_entropy burstiness transform_burstiness);

our @EXPORT_OK = qw(
  update_graph_node
  explore_users
  compute_suspicious_scores
  build_connection_report
  build_overlay_report
  overlay_sources
);

our $VERSION = '0.1.0';
Readonly my $DEFAULT_POSTS_LIMIT              => 3;
Readonly my $SECONDS_PER_HOUR                 => 3600;
Readonly my $STAT_INODE_INDEX                 => 1;
Readonly my $STAT_SIZE_INDEX                  => 7;
Readonly my $STAT_MTIME_INDEX                 => 9;
Readonly my $ENGAGEMENT_THRESHOLD_DENOMINATOR => 200;
Readonly my $SCORE_WEIGHT_BURST               => 0.35;
Readonly my $SCORE_WEIGHT_TEMPORAL            => 0.25;
Readonly my $SCORE_WEIGHT_ENGAGEMENT          => 0.20;
Readonly my $SCORE_WEIGHT_USERNAME            => 0.15;
Readonly my $SCORE_WEIGHT_NAME                => 0.05;
Readonly my $SCORE_NO_POSTS_ENGAGEMENT        => 0.40;
Readonly my $SCORE_NO_POSTS_USERNAME          => 0.35;
Readonly my $SCORE_NO_POSTS_NAME              => 0.25;
Readonly my $MINIMUM_SHARED_SOURCES           => 2;

my $update_graph_node_check = signature(
    head  => [SocialGraph, Username],
    named => [
        full_name => Optional [Maybe [Str]],
        followers => Optional [Maybe [Int]],
        following => Optional [Maybe [Int]],
    ],
    bless => 0,
);

sub update_graph_node {
    my @arguments = @_;
    my ($graph, $username, $checked_args) =
      $update_graph_node_check ->(@arguments);
    my %args = %{$checked_args};

    if (!graph_has_node($graph, $username)) {
        graph_add_node(
            $graph,
            $username,
            {
                count     => 1,
                full_name => $args{full_name} // $username,
                followers => $args{followers} // 0,
                following => $args{following} // 0,
            }
        );
        return;
    }

    my $node = graph_get_node($graph, $username);
    $node -> {count} = ($node -> {count} // 1) + 1;
    return;
}

my $explore_users_check = signature(
    named => [
        username          => Username,
        graph             => SocialGraph,
        api_keys          => Optional [Maybe [ApiKeyList]],
        cache             => Optional [Maybe [CacheData]],
        cache_path        => FilePath,
        explored          => Optional [Maybe [ExploredSet]],
        depth             => Optional [Maybe [Int]],
        max_depth         => Optional [Maybe [Int]],
        posts_limit       => Optional [Maybe [PostsLimit]],
        profile_ttl_hours => Optional [Maybe [Hours]],
        posts_ttl_hours   => Optional [Maybe [Hours]],
        graph_path        => Optional [Maybe [Str]],
        reuse_saved_cache => Optional [Maybe [Flag]],
    ],
    bless => 0,
);

sub explore_users {
    my @arguments      = @_;
    my ($checked_args) = $explore_users_check ->(@arguments);
    my %args           = %{$checked_args};

    my $username          = $args{username};
    my $api_keys          = $args{api_keys} || [];
    my $cache             = $args{cache}    || {};
    my $cache_path        = $args{cache_path};
    my $graph             = $args{graph};
    my $explored          = $args{explored} || {};
    my $depth             = $args{depth}       // 1;
    my $max_depth         = $args{max_depth}   // 2;
    my $posts_limit       = $args{posts_limit} // $DEFAULT_POSTS_LIMIT;
    my $profile_ttl_hours = $args{profile_ttl_hours};
    my $posts_ttl_hours   = $args{posts_ttl_hours};
    my $graph_path        = $args{graph_path};
    my $reuse_saved_cache = $args{reuse_saved_cache} // 1;

    if ($depth > $max_depth) {
        return;
    }
    if ($explored -> {$username}) {
        return;
    }
    $explored -> {$username} = 1;

    my $profile_data = $cache -> {$username};
    my $needs_fetch  = _needs_profile_fetch($profile_data, $profile_ttl_hours,
        $posts_ttl_hours,);
    if ($needs_fetch && $reuse_saved_cache) {
        my $saved_profile = _saved_profile($cache_path, $username, $cache);
        if (
            $saved_profile
            && !_needs_profile_fetch(
                $saved_profile, $profile_ttl_hours, $posts_ttl_hours
            )
          )
        {
            $cache -> {$username} = $saved_profile;
            $profile_data         = $saved_profile;
            $needs_fetch          = 0;
        }
    }
    if (!$needs_fetch) {
        print "[INFO] Using cached profile $username\n";
    }
    my $fetch_error_message     = q{};
    my $fetch_attempts          = 0;
    my $empty_profile_responses = 0;
    if ($needs_fetch) {
        my $fetch_result = _fetch_profile_data(
            username          => $username,
            api_keys          => $api_keys,
            cache             => $cache,
            cache_path        => $cache_path,
            graph             => $graph,
            graph_path        => $graph_path,
            posts_limit       => $posts_limit,
            profile_ttl_hours => $profile_ttl_hours,
            posts_ttl_hours   => $posts_ttl_hours,
        );
        $profile_data            = $fetch_result -> {profile_data};
        $fetch_error_message     = $fetch_result -> {fetch_error_message};
        $fetch_attempts          = $fetch_result -> {fetch_attempts};
        $empty_profile_responses = $fetch_result -> {empty_profile_responses};
    }
    if (!$needs_fetch) {
        _mark_cache_source($profile_data, 'cache');
    }

    if (!$profile_data) {
        _handle_missing_profile(
            graph                   => $graph,
            username                => $username,
            fetch_error_message     => $fetch_error_message,
            fetch_attempts          => $fetch_attempts,
            empty_profile_responses => $empty_profile_responses,
        );
        return;
    }
    if (($profile_data -> {account_type} // q{}) eq 'Private') {
        return;
    }

    update_graph_node(
        $graph,
        $username,
        full_name => $profile_data -> {full_name} // $username,
        followers => $profile_data -> {followers} // 0,
        following => $profile_data -> {following} // 0,
    );

    _explore_profile_posts(
        profile_data      => $profile_data,
        username          => $username,
        graph             => $graph,
        api_keys          => $api_keys,
        cache             => $cache,
        cache_path        => $cache_path,
        explored          => $explored,
        depth             => $depth,
        max_depth         => $max_depth,
        posts_limit       => $posts_limit,
        graph_path        => $graph_path,
        profile_ttl_hours => $profile_ttl_hours,
        posts_ttl_hours   => $posts_ttl_hours,
        reuse_saved_cache => $reuse_saved_cache,
    );
    return;
}

my %saved_cache_snapshots;

sub _saved_profile {
    my ($cache_path, $username, $cache) = @_;

    if (!-e $cache_path) {
        return;
    }
    if (cache_is_own_write($cache_path, $cache)) {
        return;
    }

    my @status    = Time::HiRes::stat($cache_path);
    my $signature = join q{:}, $status[$STAT_INODE_INDEX],
      $status[$STAT_SIZE_INDEX], $status[$STAT_MTIME_INDEX];
    my $snapshot = $saved_cache_snapshots{$cache_path};
    if (!$snapshot || $snapshot -> {signature} ne $signature) {
        $snapshot = {
            signature => $signature,
            data      => load_cache($cache_path),
        };
        $saved_cache_snapshots{$cache_path} = $snapshot;
    }

    return $snapshot -> {data}{$username};
}

sub _fetch_profile_data {
    my (%args)            = @_;
    my $username          = $args{username};
    my $api_keys          = $args{api_keys};
    my $cache             = $args{cache};
    my $cache_path        = $args{cache_path};
    my $graph             = $args{graph};
    my $graph_path        = $args{graph_path};
    my $posts_limit       = $args{posts_limit};
    my $profile_ttl_hours = $args{profile_ttl_hours};
    my $posts_ttl_hours   = $args{posts_ttl_hours};

    my $profile_data;
    my $fetch_error_message     = q{};
    my $fetch_attempts          = 0;
    my $empty_profile_responses = 0;
    my $total_keys              = scalar @{$api_keys};

    for my $key (@{$api_keys}) {
        $fetch_attempts = $fetch_attempts + 1;
        print
          "[INFO] Fetching profile $username with key $fetch_attempts/$total_keys\n";
        my $fetch_ok = eval {
            my $raw_data = fetch_profile($username, $key);
            if ($raw_data) {
                my $profile_info = extract_profile($raw_data);
                if ($profile_info -> {account_type} ne 'Private') {
                    my $posts = fetch_posts($username, $key, $posts_limit);
                    $profile_info -> {latest_posts} = $posts;
                }
                _set_cache_metadata($profile_info, $profile_ttl_hours,
                    $posts_ttl_hours,);
                $cache -> {$username} = $profile_info;
                save_cache($cache_path, $cache);
                $profile_data = $profile_info;
                _save_graph_snapshot($graph_path, $graph);
            }
            if (!$raw_data) {
                $empty_profile_responses = $empty_profile_responses + 1;
            }
            1;
        };
        if (!$fetch_ok) {
            $fetch_error_message = $EVAL_ERROR;
            next;
        }
        if ($profile_data) {
            last;
        }
    }

    return {
        profile_data            => $profile_data,
        fetch_error_message     => $fetch_error_message,
        fetch_attempts          => $fetch_attempts,
        empty_profile_responses => $empty_profile_responses,
    };
}

sub _save_graph_snapshot {
    my ($graph_path, $graph) = @_;
    if (!$graph_path) {
        return;
    }
    my $save_graph_ok = eval {
        save_graph($graph_path, $graph);
        1;
    };
    if ($save_graph_ok) {
        return;
    }
    print "[WARN] Failed to save graph snapshot: $EVAL_ERROR";
    return;
}

sub _handle_missing_profile {
    my (%args)                  = @_;
    my $graph                   = $args{graph};
    my $username                = $args{username};
    my $fetch_error_message     = $args{fetch_error_message};
    my $fetch_attempts          = $args{fetch_attempts};
    my $empty_profile_responses = $args{empty_profile_responses};

    update_graph_node(
        $graph,
        $username,
        full_name => $username,
        followers => 0,
        following => 0,
    );
    if ($fetch_error_message ne q{}) {
        print
          "[WARN] Could not fetch profile for $username: $fetch_error_message";
        return;
    }
    if ($fetch_attempts > 0) {
        my $msg = "[WARN] No profile data returned for $username";
        $msg = $msg . " after $fetch_attempts API key attempts";
        $msg = $msg . " ($empty_profile_responses empty responses)\n";
        print $msg;
    }
    return;
}

sub _explore_profile_posts {
    my (%args)            = @_;
    my $profile_data      = $args{profile_data};
    my $username          = $args{username};
    my $graph             = $args{graph};
    my $api_keys          = $args{api_keys};
    my $cache             = $args{cache};
    my $cache_path        = $args{cache_path};
    my $explored          = $args{explored};
    my $depth             = $args{depth};
    my $max_depth         = $args{max_depth};
    my $posts_limit       = $args{posts_limit};
    my $graph_path        = $args{graph_path};
    my $profile_ttl_hours = $args{profile_ttl_hours};
    my $posts_ttl_hours   = $args{posts_ttl_hours};

    for my $post (@{$profile_data -> {latest_posts} || []}) {
        _explore_post_relations(
            post              => $post,
            username          => $username,
            graph             => $graph,
            api_keys          => $api_keys,
            cache             => $cache,
            cache_path        => $cache_path,
            explored          => $explored,
            depth             => $depth,
            max_depth         => $max_depth,
            posts_limit       => $posts_limit,
            graph_path        => $graph_path,
            profile_ttl_hours => $profile_ttl_hours,
            posts_ttl_hours   => $posts_ttl_hours,
            reuse_saved_cache => $args{reuse_saved_cache},
        );
    }
    return;
}

sub _explore_post_relations {
    my (%args)    = @_;
    my $post      = $args{post};
    my $username  = $args{username};
    my $graph     = $args{graph};
    my @relations = (
        ['mentions',     'mention'],
        ['tagged_users', 'tag'],
        ['commenters',   'comment'],
    );
    for my $relation (@relations) {
        my ($relation_key, $interaction_type) = @{$relation};
        for my $related_user (@{$post -> {$relation_key} || []}) {
            if (   !defined $related_user
                || $related_user eq q{}
                || $related_user eq $username)
            {
                next;
            }
            update_graph_node($graph, $related_user,
                full_name => $related_user);
            _upsert_interaction_edge(
                graph            => $graph,
                username         => $username,
                related_user     => $related_user,
                interaction_type => $interaction_type,
                post_id          => $post -> {post_id},
            );
            explore_users(
                username          => $related_user,
                api_keys          => $args{api_keys},
                cache             => $args{cache},
                cache_path        => $args{cache_path},
                graph             => $graph,
                explored          => $args{explored},
                depth             => $args{depth} + 1,
                max_depth         => $args{max_depth},
                posts_limit       => $args{posts_limit},
                graph_path        => $args{graph_path},
                profile_ttl_hours => $args{profile_ttl_hours},
                posts_ttl_hours   => $args{posts_ttl_hours},
                reuse_saved_cache => $args{reuse_saved_cache},
            );
        }
    }
    return;
}

sub _needs_profile_fetch {
    my ($profile_data, $profile_ttl_hours, $posts_ttl_hours) = @_;
    if (!$profile_data) {
        return 1;
    }

    my $profile_fresh = _is_profile_fresh($profile_data, $profile_ttl_hours);
    if (!$profile_fresh) {
        return 1;
    }

    my $account_type = $profile_data -> {account_type} // q{};
    if ($account_type eq 'Private') {
        return 0;
    }

    my $posts_fresh = _are_posts_fresh($profile_data, $posts_ttl_hours);
    if (!$posts_fresh) {
        return 1;
    }
    return 0;
}

sub _is_profile_fresh {
    my ($profile_data, $profile_ttl_hours) = @_;
    my $cache_meta = _cache_meta_hash($profile_data);
    my $cached_at  = $cache_meta -> {profile_cached_at};
    return _is_cache_timestamp_fresh($cached_at, $profile_ttl_hours);
}

sub _are_posts_fresh {
    my ($profile_data, $posts_ttl_hours) = @_;
    if (!exists $profile_data -> {latest_posts}) {
        return 0;
    }
    my $cache_meta = _cache_meta_hash($profile_data);
    my $cached_at  = $cache_meta -> {posts_cached_at};
    return _is_cache_timestamp_fresh($cached_at, $posts_ttl_hours);
}

sub _is_cache_timestamp_fresh {
    my ($cached_at, $ttl_hours) = @_;
    if (!defined $ttl_hours) {
        return 1;
    }
    if (!defined $cached_at || $cached_at eq q{}) {
        return 0;
    }
    if ($ttl_hours <= 0) {
        return 0;
    }
    if ($cached_at !~ /^\d+$/xms) {
        return 0;
    }
    my $ttl_seconds = _hours_to_seconds($ttl_hours);
    my $expires_at  = $cached_at + $ttl_seconds;
    my $now_epoch   = time;
    if ($now_epoch <= $expires_at) {
        return 1;
    }
    return 0;
}

sub _hours_to_seconds {
    my ($hours) = @_;
    return $hours * $SECONDS_PER_HOUR;
}

sub _cache_meta_hash {
    my ($profile_data) = @_;
    if (ref($profile_data -> {cache_meta}) eq 'HASH') {
        return $profile_data -> {cache_meta};
    }
    return {};
}

sub _set_cache_metadata {
    my ($profile_info, $profile_ttl_hours, $posts_ttl_hours) = @_;
    my $now_epoch  = time;
    my $cache_meta = {
        profile_cached_at => $now_epoch,
        last_source       => 'api',
    };
    if (defined $profile_ttl_hours) {
        $cache_meta -> {profile_expires_at} =
          $now_epoch + _hours_to_seconds($profile_ttl_hours);
    }

    if (exists $profile_info -> {latest_posts}) {
        $cache_meta -> {posts_cached_at} = $now_epoch;
        if (defined $posts_ttl_hours) {
            $cache_meta -> {posts_expires_at} =
              $now_epoch + _hours_to_seconds($posts_ttl_hours);
        }
    }

    $profile_info -> {cache_meta} = $cache_meta;
    return;
}

sub _mark_cache_source {
    my ($profile_data, $source) = @_;
    my $cache_meta = {};
    if (ref($profile_data -> {cache_meta}) eq 'HASH') {
        $cache_meta = $profile_data -> {cache_meta};
    }
    $cache_meta   -> {last_source} = $source;
    $profile_data -> {cache_meta}  = $cache_meta;
    return;
}

sub _upsert_interaction_edge {
    my (%args)           = @_;
    my $graph            = $args{graph};
    my $username         = $args{username};
    my $related_user     = $args{related_user};
    my $interaction_type = $args{interaction_type};
    my $post_id          = $args{post_id};

    if (graph_has_edge($graph, $username, $related_user)) {
        my $edge_data    = graph_get_edge($graph, $username, $related_user);
        my $interactions = $edge_data -> {interactions} || [];
        push @{$interactions},
          {
            type    => $interaction_type,
            post_id => $post_id,
          };
        $edge_data -> {interactions} = $interactions;
        $edge_data -> {weight}       = ($edge_data -> {weight} // 1) + 1;
        graph_add_edge($graph, $username, $related_user, $edge_data);
        return;
    }

    graph_add_edge(
        $graph,
        $username,
        $related_user,
        {
            interactions => [
                {
                    type    => $interaction_type,
                    post_id => $post_id,
                }
            ],
            weight => 1,
        }
    );
    return;
}

my $compute_suspicious_scores_check =
  signature(positional => [CacheData, SocialGraph, Username]);

sub compute_suspicious_scores {
    my @arguments = @_;
    my ($cache, $graph, $main_user) =
      $compute_suspicious_scores_check ->(@arguments);

    for my $node (graph_nodes($graph)) {
        if ($node eq $main_user) {
            next;
        }
        if (graph_degree($graph, $node) != 1) {
            next;
        }
        if (!graph_has_edge($graph, $main_user, $node)) {
            next;
        }

        my $profile = $cache -> {$node};
        if (!$profile || !exists $profile -> {latest_posts}) {
            next;
        }

        my $posts = $profile -> {latest_posts} || [];
        my @post_dates;
        my $total_interactions = 0;

        for my $post (@{$posts}) {
            my $date_val = $post -> {date};
            my $parsed   = _parse_date($date_val);
            if ($parsed) {
                push @post_dates, $parsed;
            }

            $total_interactions +=
              ($post -> {likes} // 0) + ($post -> {comments} // 0);
        }

        @post_dates = sort { $a -> epoch <=> $b -> epoch } @post_dates;
        my $has_posts = 0;
        if (@post_dates) {
            $has_posts = 1;
        }

        my $temporal         = 0.0;
        my $burstiness_score = 0.0;
        my $avg_interactions = 0.0;

        if ($has_posts) {
            $temporal         = temporal_entropy(\@post_dates);
            $burstiness_score = burstiness(\@post_dates);
        }

        if (@{$posts}) {
            $avg_interactions = $total_interactions / scalar @{$posts};
        }

        my $name_entropy     = entropy($profile -> {full_name} // q{});
        my $username_entropy = entropy($profile -> {username}  // q{});
        my $followers        = $profile -> {followers} // 0;

        my $engagement_ratio = 0.0;
        if ($followers > 0) {
            $engagement_ratio = $avg_interactions / $followers;
        }

        my $threshold        = 1 / $ENGAGEMENT_THRESHOLD_DENOMINATOR;
        my $engagement_score = 1.0;
        if ($engagement_ratio < $threshold) {
            $engagement_score = $engagement_ratio / $threshold;
        }

        my $username_score = 1 / (1 + $username_entropy);
        my $name_score     = 1 / (1 + $name_entropy);

        my $final_score = 0.0;
        if ($has_posts) {
            my $temporal_score_adj = 1 / (1 + ($temporal / 2));
            my $temporal_fuzzy = transform_burstiness($temporal_score_adj);
            my $burst_fuzzy    = transform_burstiness($burstiness_score);
            my $engage_fuzzy   = transform_burstiness($engagement_score);
            my $uname_fuzzy    = transform_burstiness($username_score);
            my $name_fuzzy     = transform_burstiness($name_score);

            $final_score =
              $SCORE_WEIGHT_BURST * $burst_fuzzy +
              $SCORE_WEIGHT_TEMPORAL * $temporal_fuzzy +
              $SCORE_WEIGHT_ENGAGEMENT * $engage_fuzzy +
              $SCORE_WEIGHT_USERNAME * $uname_fuzzy +
              $SCORE_WEIGHT_NAME * $name_fuzzy;
        }

        if (!$has_posts) {
            my $engage_fuzzy = transform_burstiness($engagement_score);
            my $uname_fuzzy  = transform_burstiness($username_score);
            my $name_fuzzy   = transform_burstiness($name_score);

            $final_score =
              $SCORE_NO_POSTS_ENGAGEMENT * $engage_fuzzy +
              $SCORE_NO_POSTS_USERNAME * $uname_fuzzy +
              $SCORE_NO_POSTS_NAME * $name_fuzzy;
        }

        $profile -> {suspicious_score} = {
            temporal_entropy => $temporal,
            name_entropy     => $name_entropy,
            username_entropy => $username_entropy,
            burstiness       => $burstiness_score,
            engagement_score => $engagement_score,
            final_score      => $final_score,
        };
    }
    return;
}

my $build_connection_report_check =
  signature(positional => [SocialGraph, Username, Username]);

sub build_connection_report {
    my @arguments = @_;
    my ($graph, $left_user, $right_user) =
      $build_connection_report_check ->(@arguments);
    my $path = graph_shortest_path($graph, $left_user, $right_user);
    my $shared_neighbors =
      graph_shared_neighbors($graph, $left_user, $right_user);
    my $has_connection = 0;
    if (@{$path}) {
        $has_connection = 1;
    }

    my $is_direct_connection = 0;
    if (graph_has_edge($graph, $left_user, $right_user)) {
        $is_direct_connection = 1;
    }
    if (graph_has_edge($graph, $right_user, $left_user)) {
        $is_direct_connection = 1;
    }

    my $path_length = 0;
    if (@{$path} > 1) {
        $path_length = scalar(@{$path}) - 1;
    }

    return {
        has_connection   => $has_connection,
        is_direct        => $is_direct_connection,
        path             => $path,
        path_length      => $path_length,
        shared_neighbors => $shared_neighbors,
        shared_count     => scalar @{$shared_neighbors},
    };
}

my $build_overlay_report_check =
  signature(positional => [SocialGraph, ArrayRef [Username]]);

sub build_overlay_report {
    my @arguments = @_;
    my ($graph, $seeds) = $build_overlay_report_check ->(@arguments);
    my @pairs;
    my @bridges;
    my %seed_node_counts = map { $_ => 0 } @{$seeds};
    my %is_seed          = map { $_ => 1 } @{$seeds};

    for my $left_index (0 .. $#{$seeds}) {
        for my $right_index ($left_index + 1 .. $#{$seeds}) {
            my $left_user  = $seeds -> [$left_index];
            my $right_user = $seeds -> [$right_index];
            my $report =
              build_connection_report($graph, $left_user, $right_user);
            push @pairs,
              {
                left  => $left_user,
                right => $right_user,
                %{$report},
              };
        }
    }

    my %degree;
    my $edges = $graph -> {edges};
    for my $source (keys %{$edges}) {
        for my $target (keys %{$edges -> {$source} || {}}) {
            $degree{$source}++;
            $degree{$target}++;
        }
    }

    for my $node (sort { $a cmp $b } graph_nodes($graph)) {
        my $sources = overlay_sources($graph, $node);
        for my $source (@{$sources}) {
            if (exists $seed_node_counts{$source}) {
                $seed_node_counts{$source} = $seed_node_counts{$source} + 1;
            }
        }
        if (scalar @{$sources} < $MINIMUM_SHARED_SOURCES) {
            next;
        }
        my $node_is_seed = 0;
        if ($is_seed{$node}) {
            $node_is_seed = 1;
        }
        push @bridges,
          {
            id      => $node,
            sources => $sources,
            is_seed => $node_is_seed,
            degree  => $degree{$node} // 0,
          };
    }

    @bridges = sort { _compare_bridges($a, $b) } @bridges;

    return {
        seeds            => [@{$seeds}],
        pairs            => \@pairs,
        bridges          => \@bridges,
        seed_node_counts => \%seed_node_counts,
    };
}

sub _compare_bridges {
    my ($left_bridge, $right_bridge) = @_;
    my $left_sources  = scalar @{$left_bridge  -> {sources}};
    my $right_sources = scalar @{$right_bridge -> {sources}};

    return
         $right_sources <=> $left_sources
      || $right_bridge -> {degree} <=> $left_bridge -> {degree}
      || $left_bridge -> {id} cmp $right_bridge -> {id};
}

my $overlay_sources_check = signature(positional => [SocialGraph, NodeId]);

sub overlay_sources {
    my @arguments = @_;
    my ($graph, $node) = $overlay_sources_check ->(@arguments);
    my $attributes = graph_get_node($graph, $node) || {};
    my $sources    = $attributes -> {overlay_sources};
    if (ref($sources) ne 'ARRAY') {
        return [];
    }

    my @valid_sources = grep { defined && $_ ne q{} } @{$sources};
    return \@valid_sources;
}

sub _parse_date {
    my ($value) = @_;
    if (!defined $value || $value eq q{}) {
        return;
    }

    my $parsed;
    my $parsed_ok = eval {
        if ($value =~ /^\d+(?:[.]\d+)?$/xms) {
            $parsed = localtime $value;
        }

        if ($value !~ /^\d+(?:[.]\d+)?$/xms) {
            my $normalized = $value;
            $normalized =~ s/Z$//xms;
            $normalized =~ s/T/ /xms;

            if ($normalized =~ /[.]\d+$/xms) {
                $normalized =~ s/[.]\d+$//xms;
            }

            $parsed =
              Time::Piece -> strptime($normalized, '%Y-%m-%d %H:%M:%S');
        }
        1;
    };
    if (!$parsed_ok) {
        return;
    }

    return $parsed;
}

1;

package FAIR::API;

use strict;
use warnings;
use Exporter 'import';
use Carp    qw(croak);
use English qw(-no_match_vars);
use HTTP::Tiny;
use JSON::PP qw(decode_json encode_json);
use Readonly;
use Type::Params    qw(signature);
use Types::Standard qw(Maybe Optional Str);

use FAIR::Types qw(PostsLimit Profile Username);
use Time::HiRes qw(sleep);

our $VERSION = '0.1.0';

our @EXPORT_OK = qw(
  load_api_keys
  fetch_profile
  extract_profile
  fetch_posts
);

Readonly my $BASE_URL                    => 'https://api.apify.com/v2';
Readonly my $DEFAULT_POSTS_LIMIT         => 3;
Readonly my $MAX_APIFY_RETRY_ATTEMPTS    => 3;
Readonly my $APIFY_RETRY_STATUS          => q{599};
Readonly my $INITIAL_RETRY_DELAY_SECONDS => 1;
Readonly my $NAMED_KEY_PATTERN =>
  qr/\A\s*(?:export\s+)?[[:alpha:]_]\w*\s*=(?!=)(.*)\z/xms;

my $load_api_keys_check = signature(positional => [Optional [Maybe [Str]]]);

sub load_api_keys {
    my @arguments = @_;
    my ($path) = $load_api_keys_check ->(@arguments);
    if (!defined $path || !-e $path) {
        die "API keys file not found\n";
    }

    my @lines = _read_lines($path);
    my @keys;

    for my $line (@lines) {
        chomp $line;
        if ($line =~ /^\s*$/xms) {
            next;
        }
        if ($line =~ /^\s*\#/xms) {
            next;
        }

        my $value = $line;
        if ($line =~ $NAMED_KEY_PATTERN) {
            $value = $1;
        }
        $value =~ s/^\s+//xms;
        $value =~ s/\s+$//xms;
        $value =~ s/^['"]//xms;
        $value =~ s/['"]$//xms;
        if ($value ne q{}) {
            push @keys, $value;
        }
    }

    if (!@keys) {
        die "No API keys found\n";
    }
    return \@keys;
}

my $fetch_profile_check = signature(positional => [Username, Str]);

sub fetch_profile {
    my @arguments = @_;
    my ($username, $token) = $fetch_profile_check ->(@arguments);
    my $input_data = {
        directUrls  => ["https://www.instagram.com/$username/"],
        resultsType => 'details',
    };

    my $items =
      _run_actor_and_get_items('apify/instagram-scraper', $input_data,
        $token);
    if (@{$items}) {
        return $items -> [0];
    }
    return;
}

my $extract_profile_check =
  signature(positional => [Optional [Maybe [Profile]]]);

sub extract_profile {
    my @arguments = @_;
    my ($data) = $extract_profile_check ->(@arguments);
    if (!$data) {
        return;
    }

    my $account_type = 'Public';
    if ($data -> {private}) {
        $account_type = 'Private';
    }

    return {
        full_name    => $data -> {fullName}  // q{},
        username     => $data -> {username}  // q{},
        biography    => $data -> {biography} // q{},
        account_type => $account_type,
        followers    => $data -> {followersCount} // 0,
        following    => $data -> {followsCount}   // 0,
        posts        => $data -> {postsCount}     // 0,
    };
}

my $fetch_posts_check =
  signature(positional => [Username, Str, Optional [Maybe [PostsLimit]]]);

sub fetch_posts {
    my @arguments = @_;
    my ($username, $token, $limit) = $fetch_posts_check ->(@arguments);
    if (!defined $limit) {
        $limit = $DEFAULT_POSTS_LIMIT;
    }

    my $input_data = {
        username     => [$username],
        resultsLimit => $limit,
    };

    my $posts =
      _run_actor_and_get_items('nH2AHrwxeTRJoN5hX', $input_data, $token);

    my @formatted;
    for my $post (@{$posts}) {
        my @tagged_users =
          map { $_ -> {username} // q{} } @{$post -> {taggedUsers} || []};

        my %commenters;
        for my $comment (@{$post -> {latestComments} || []}) {
            my $owner = $comment -> {ownerUsername};
            if (!defined $owner || $owner eq q{}) {
                next;
            }
            $commenters{$owner} = 1;
        }

        push @formatted,
          {
            post_id      => $post -> {id}           // q{},
            date         => $post -> {timestamp}    // q{},
            location     => $post -> {locationName} // q{},
            mentions     => $post -> {mentions}     // [],
            tagged_users => \@tagged_users,
            commenters   => [sort keys %commenters],
            likes        => $post -> {likesCount} // 0,
            comments     => scalar(@{$post -> {latestComments} || []}),
          };

        if (@formatted >= $limit) {
            last;
        }
    }

    return \@formatted;
}

sub _run_actor_and_get_items {
    my ($actor_id, $input_data, $token) = @_;
    if ($token eq q{}) {
        die "Missing API token\n";
    }

    my $http = HTTP::Tiny -> new(timeout => 60, agent => 'FAIR-Perl/1.0');
    my $actor_path = _normalize_actor_id($actor_id);

    my $sync_url =
      "$BASE_URL/acts/$actor_path/run-sync-get-dataset-items?token="
      . _url_escape($token);
    my $sync_resp = _post_sync_with_retry($http, $sync_url, $input_data);

    if (!$sync_resp -> {success}) {
        my $status = $sync_resp -> {status};
        my $reason = $sync_resp -> {reason};
        die "Apify actor call failed: $status $reason\n";
    }

    my $payload;
    my $decode_ok = eval {
        $payload = decode_json($sync_resp -> {content});
        1;
    };
    if (!$decode_ok) {
        croak "Apify response decode failed: $EVAL_ERROR";
    }

    return _extract_items_from_payload($payload);
}

sub _post_sync_with_retry {
    my ($http, $sync_url, $input_data) = @_;
    my $delay_seconds = $INITIAL_RETRY_DELAY_SECONDS;

    for my $attempt (2 .. $MAX_APIFY_RETRY_ATTEMPTS) {
        my $response = _post_json($http, $sync_url, $input_data);
        if (!_is_busy($response)) {
            return $response;
        }

        print
          "[WARN] Apify returned status $response->{status}, retrying in $delay_seconds second(s)\n";
        my $sleep_result = sleep $delay_seconds;
        if (!defined $sleep_result) {
            return $response;
        }
        $delay_seconds = $delay_seconds * 2;
    }

    return _post_json($http, $sync_url, $input_data);
}

sub _post_json {
    my ($http, $url, $input_data) = @_;

    return $http -> post(
        $url,
        {
            headers => {'Content-Type' => 'application/json'},
            content => encode_json($input_data),
        }
    );
}

sub _is_busy {
    my ($response) = @_;

    if ($response -> {success}) {
        return 0;
    }
    my $status = $response -> {status} // q{};
    return "$status" eq $APIFY_RETRY_STATUS;
}

sub _normalize_actor_id {
    my ($actor_id) = @_;
    $actor_id =~ s{/}{~}gxms;
    return $actor_id;
}

sub _url_escape {
    my ($text) = @_;
    $text =~ s/([^\w.~-])/sprintf '%%%02X', ord $1/egxms;
    return $text;
}

sub _read_lines {
    my ($path) = @_;
    open my $fh, '<:encoding(UTF-8)', $path
      or die "Cannot read $path: $OS_ERROR\n";
    my @lines = <$fh>;
    close $fh or die "Cannot close $path: $OS_ERROR\n";
    return @lines;
}

sub _extract_items_from_payload {
    my ($payload) = @_;
    if (ref($payload) eq 'ARRAY') {
        return $payload;
    }
    if (ref($payload) eq 'HASH') {
        if (ref($payload -> {data}) eq 'ARRAY') {
            return $payload -> {data};
        }
    }
    return [];
}

1;

package FAIR::Network::Profile;

use strict;
use warnings;
use Getopt::Long qw(GetOptionsFromArray);
use Readonly;

use FAIR::Component::Graph::Score;
use FAIR::Component::Profile::Build;
use FAIR::Component::Profile::Report;
use FAIR::Component::Visualization::Render;
use FAIR::Handle  qw(normalize_handle);
use FAIR::Storage qw(data_path);
use Type::Params  qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.1';

Readonly my $DEFAULT_DEPTH => 2;
Readonly my $DEFAULT_POSTS => 3;

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);
    my ($depth, $no_cache, $posts, $posts_ttl_hours, $profile_ttl_hours,
        $suspicious_calc, $username,);
    my @result;

    $depth = $DEFAULT_DEPTH;
    $posts = $DEFAULT_POSTS;

    GetOptionsFromArray(
        $message,
        'username=s'          => \$username,
        'depth=i'             => \$depth,
        'posts=i'             => \$posts,
        'no-cache'            => \$no_cache,
        'suspicious-calc'     => \$suspicious_calc,
        'profile-ttl-hours=i' => \$profile_ttl_hours,
        'posts-ttl-hours=i'   => \$posts_ttl_hours,
    );

    my $normalized = normalize_handle($username);
    if (exists $normalized -> {error}) {
        return $normalized -> {error};
    }
    $username = $normalized -> {handle};
    if ($username eq q{}) {
        return 0;
    }

    if (defined $profile_ttl_hours && $profile_ttl_hours < 0) {
        return "--profile-ttl-hours must be >= 0\n";
    }

    if (defined $posts_ttl_hours && $posts_ttl_hours < 0) {
        return "--posts-ttl-hours must be >= 0\n";
    }

    my $cache_path = data_path('cache.json');
    my $graph_path = data_path("graph_${username}.json");
    my $html_path  = data_path("graph_${username}.html");

    push @result, "[INFO] API keys and cache loaded successfully.\n";
    push @result,
      "Analyzing profile set: $username (depth=$depth, posts=$posts)\n";
    push @result,
      "[INFO] Starting recursive exploration and graph generation...\n";

    my @cache_flags;
    if ($no_cache) {
        push @cache_flags, '--no-cache';
    }
    if (defined $profile_ttl_hours) {
        push @cache_flags, '--profile-ttl-hours' => $profile_ttl_hours;
    }
    if (defined $posts_ttl_hours) {
        push @cache_flags, '--posts-ttl-hours' => $posts_ttl_hours;
    }

    FAIR::Component::Profile::Build -> new(
        [
            '--cache-path' => $cache_path,
            '--depth'      => $depth,
            '--graph-path' => $graph_path,
            '--keys-path'  => 'keys.env',
            '--posts'      => $posts,
            '--username'   => $username,
            @cache_flags,
        ]
    );

    if ($suspicious_calc) {
        FAIR::Component::Graph::Score -> new(
            [
                '--cache-path' => $cache_path,
                '--graph-path' => $graph_path,
                '--username'   => $username,
            ]
        );
    }
    my @render_message = (
        '--cache-path'  => $cache_path,
        '--graph-path'  => $graph_path,
        '--output-file' => $html_path,
        '--username'    => $username,
    );

    if ($suspicious_calc) {
        push @render_message, '--suspicious-calc';
    }

    my $html_file =
      FAIR::Component::Visualization::Render -> new(\@render_message);
    if (!$html_file) {
        push @result, "[WARN] Failed to generate HTML graph\n";
    }
    if ($html_file) {
        push @result, "[INFO] Graph written to $html_file\n";
    }
    push @result,
      "[INFO] Analysis saved to $graph_path (combine profiles with --overlay)\n";

    my $profile_json = FAIR::Component::Profile::Report -> new(
        [
            '--cache-path' => $cache_path,
            '--username'   => $username,
        ]
    );
    if ($profile_json) {
        push @result, $profile_json;
    }

    return @result;
}

1;

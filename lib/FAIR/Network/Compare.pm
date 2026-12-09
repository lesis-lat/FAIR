package FAIR::Network::Compare;

use strict;
use warnings;
use Getopt::Long qw(GetOptionsFromArray);
use Readonly;

use FAIR::Component::Profile::Build;
use FAIR::Component::Profile::Report;
use FAIR::Network::Overlay;
use FAIR::Handle  qw(normalize_handle normalize_handle_list);
use FAIR::Storage qw(data_path);
use Type::Params  qw(signature);

use FAIR::Types qw(CliArguments);

our $VERSION = '0.0.2';

Readonly my $DEFAULT_DEPTH => 2;
Readonly my $DEFAULT_POSTS => 3;

my $new_check = signature(method => 1, positional => [CliArguments]);

sub new {
    my @arguments = @_;
    my ($self, $message) = $new_check ->(@arguments);
    my ($depth, $no_cache, $posts, $posts_ttl_hours, $profile_ttl_hours,
        $suspicious_calc, $username, @compare_with,);
    my @result;

    $depth = $DEFAULT_DEPTH;
    $posts = $DEFAULT_POSTS;

    GetOptionsFromArray(
        $message,
        'username=s'          => \$username,
        'compare-with=s'      => \@compare_with,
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

    my $selection = normalize_handle_list(@compare_with);
    if (exists $selection -> {error}) {
        return $selection -> {error};
    }
    @compare_with = @{$selection -> {handles}};
    if (!@compare_with) {
        return 0;
    }

    if (defined $profile_ttl_hours && $profile_ttl_hours < 0) {
        return "--profile-ttl-hours must be >= 0\n";
    }

    if (defined $posts_ttl_hours && $posts_ttl_hours < 0) {
        return "--posts-ttl-hours must be >= 0\n";
    }

    for my $other_user (@compare_with) {
        if ($other_user eq $username) {
            return "--compare-with must be different from --username\n";
        }
    }

    my $cache_path = data_path('cache.json');
    my @seeds      = ($username, @compare_with);

    push @result, "[INFO] API keys and cache loaded successfully.\n";
    push @result,
        'Analyzing profile set: '
      . join(' vs ', @seeds)
      . " (depth=$depth, posts=$posts)\n";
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

    for my $seed (@seeds) {
        FAIR::Component::Profile::Build -> new(
            [
                '--cache-path' => $cache_path,
                '--depth'      => $depth,
                '--graph-path' => data_path("graph_${seed}.json"),
                '--keys-path'  => 'keys.env',
                '--posts'      => $posts,
                '--username'   => $seed,
                @cache_flags,
            ]
        );
    }

    my @overlay_message = ('--cache-path' => $cache_path);
    for my $seed (@seeds) {
        push @overlay_message, '--overlay' => $seed;
    }
    if ($suspicious_calc) {
        push @overlay_message, '--suspicious-calc';
    }
    push @result, FAIR::Network::Overlay -> new(\@overlay_message);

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

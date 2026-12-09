#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use English qw(-no_match_vars);
use File::Spec;
use Readonly;
use Test::More;

use File::Path qw(make_path);

use FAIR::Cache qw(new_graph graph_add_node graph_add_edge save_graph);
use FAIR::Test::Directory;

our $VERSION = '0.1.0';

Readonly my $AT => chr 64;

Readonly my $EXIT_STATUS_SHIFT => 8;
Readonly my $E_ACUTE           => chr 0xE9;

my $repository = File::Spec -> catdir($FindBin::Bin, q{..}, q{..});

sub run_fair {
    my (@arguments) = @_;

    return run_fair_in($repository, @arguments);
}

sub run_fair_in {
    my ($directory, @arguments) = @_;

    my $library = File::Spec -> catdir($repository, 'lib');
    my $script  = File::Spec -> catfile($repository, 'fair.pl');
    my $command = join q{ },
      map { quotemeta } ($EXECUTABLE_NAME, "-I$library", $script, @arguments);

    my $output = qx{cd @{[quotemeta $directory]} && $command 2>&1};    ## no critic (InputOutput::ProhibitBacktickOperators)

    return {
        output => $output,
        status => $CHILD_ERROR >> $EXIT_STATUS_SHIFT,
    };
}

plan tests => 10;

subtest 'the banner documents the interface' => sub {
    plan tests => 5;

    my $result = run_fair();

    is($result   -> {status}, 0, 'running without arguments exits cleanly');
    like($result -> {output}, qr/Core\sCommands/xms, 'the banner is printed');
    like($result -> {output},
        qr/--username/xms, 'the username option is named');
    like($result -> {output},
        qr/--compare-with/xms, 'the comparison option is named');
    like($result -> {output}, qr/--depth/xms, 'the depth option is named');
};

subtest 'comparing a profile with itself is refused' => sub {
    plan tests => 1;

    my $result = run_fair('--username', 'alice', '--compare-with', 'alice');

    like(
        $result -> {output},
        qr/--compare-with\smust\sbe\sdifferent\sfrom\s--username/xms,
        'the self comparison is explained'
    );
};

subtest 'a negative profile window is refused' => sub {
    plan tests => 1;

    my $result = run_fair('--username', 'alice', '--profile-ttl-hours', '-5');

    like(
        $result -> {output},
        qr/--profile-ttl-hours\smust\sbe\s>=\s0/xms,
        'the negative window is explained'
    );
};

subtest 'a negative posts window is refused' => sub {
    plan tests => 1;

    my $result = run_fair('--username', 'alice', '--posts-ttl-hours', '-1');

    like(
        $result -> {output},
        qr/--posts-ttl-hours\smust\sbe\s>=\s0/xms,
        'the negative window is explained'
    );
};

subtest 'an overlay needs two saved profiles' => sub {
    plan tests => 2;

    my $result = run_fair('--overlay', 'alice');
    like(
        $result -> {output},
        qr/needs\sat\sleast\stwo\sdifferent\sprofiles/xms,
        'a single profile is refused'
    );

    $result = run_fair('--overlay', '../etc,alice');
    like(
        $result -> {output},
        qr/Invalid\sInstagram\shandle/xms,
        'a path is not a handle'
    );
};

subtest 'an overlay names the analyses that are missing' => sub {
    plan tests => 2;

    my $workspace = FAIR::Test::Directory -> new();
    my $result    = run_fair_in($workspace, '--overlay', 'alice,bob');

    like(
        $result -> {output},
        qr/No\ssaved\sanalysis\sfor\s[@]alice/xms,
        'alice is missing'
    );
    like(
        $result -> {output},
        qr/perl\sfair[.]pl\s--username\sbob/xms,
        'the fix is suggested'
    );
};

subtest 'saved analyses are overlaid without the API' => sub {
    plan tests => 4;

    my $workspace = FAIR::Test::Directory -> new();
    make_path(File::Spec -> catdir($workspace, 'data'));

    my $alice_graph = new_graph(directed => 1);
    graph_add_node($alice_graph, 'alice');
    graph_add_node($alice_graph, 'shared');
    graph_add_edge($alice_graph, 'alice', 'shared',
        {weight => 1, interactions => [{type => 'comment'}]});
    save_graph(File::Spec -> catfile($workspace, 'data', 'graph_alice.json'),
        $alice_graph);

    my $bob_graph = new_graph(directed => 1);
    graph_add_node($bob_graph, 'bob');
    graph_add_node($bob_graph, 'shared');
    graph_add_edge($bob_graph, 'shared', 'bob',
        {weight => 1, interactions => [{type => 'tag'}]});
    save_graph(File::Spec -> catfile($workspace, 'data', 'graph_bob.json'),
        $bob_graph);

    my $result =
      run_fair_in($workspace, '--overlay', 'alice', '--overlay', 'bob');

    like(
        $result -> {output},
        qr/[@]alice\s<->\s[@]bob:\sconnected\s[(]2\shops[)]/xms,
        'the path through the shared account is reported'
    );
    like(
        $result -> {output},
        qr/shared\s[(]alice,\sbob[)]/xms,
        'the shared account is listed'
    );
    ok(
        -e File::Spec -> catfile($workspace, 'data',
            'graph_alice-vs-bob.html'),
        'the overlay page is written'
    );
    ok(
        -e File::Spec -> catfile($workspace, 'data',
            'graph_alice-vs-bob.json'),
        'the merged graph is written'
    );
};

subtest 'every saved analysis is overlaid with all' => sub {
    plan tests => 4;

    my $workspace = FAIR::Test::Directory -> new();
    make_path(File::Spec -> catdir($workspace, 'data'));

    for my $profile ('alice', 'bob', 'carol') {
        my $graph = new_graph(directed => 1);
        graph_add_node($graph, $profile);
        graph_add_node($graph, 'shared');
        graph_add_edge($graph, $profile, 'shared',
            {weight => 1, interactions => [{type => 'comment'}]});
        save_graph(
            File::Spec -> catfile($workspace, 'data',
                "graph_${profile}.json"),
            $graph
        );
    }

    my $earlier_overlay = new_graph(directed => 1);
    graph_add_node($earlier_overlay, 'alice', {overlay_sources => ['alice']});
    save_graph(
        File::Spec -> catfile($workspace, 'data', 'graph_old_overlay.json'),
        $earlier_overlay);

    my $result = run_fair_in($workspace, '--overlay', 'all');

    like(
        $result -> {output},
        qr/Overlaying\s3\ssaved\sprofiles:\salice,\sbob,\scarol/xms,
        'every saved analysis is found'
    );
    unlike($result -> {output},
        qr/old_overlay/xms, 'an earlier overlay is not taken for a profile');
    like(
        $result -> {output},
        qr/shared\s[(]alice,\sbob,\scarol[)]/xms,
        'the account shared by all three is listed'
    );
    ok(
        -e File::Spec -> catfile($workspace, 'data',
            'graph_all-profiles.html'),
        'the page with every profile is written'
    );
};

subtest 'handles are cleaned before they are used' => sub {
    plan tests => 2;

    my $workspace = FAIR::Test::Directory -> new();
    make_path(File::Spec -> catdir($workspace, 'data'));
    for my $profile ('alice', 'bob') {
        my $graph = new_graph(directed => 1);
        graph_add_node($graph, $profile);
        save_graph(
            File::Spec -> catfile($workspace, 'data',
                "graph_${profile}.json"),
            $graph
        );
    }

    my $result = run_fair_in($workspace, '--overlay',
        q{ } . $AT . 'alice, ' . $AT . 'bob ');
    like(
        $result -> {output},
        qr/Overlaying\s2\ssaved\sprofiles:\salice,\sbob/xms,
        'the @ and spaces are dropped from overlay handles'
    );

    $result =
      run_fair('--username', 'alice', '--compare-with', $AT . 'alice');
    like(
        $result -> {output},
        qr/--compare-with\smust\sbe\sdifferent/xms,
        'an @ does not hide a comparison with itself'
    );
};

subtest 'a handle that is not an Instagram handle is refused' => sub {
    plan tests => 5;

    my $hostile   = q{x';alert(1);'};
    my $workspace = FAIR::Test::Directory -> new();

    my $result = run_fair_in($workspace, '--username', $hostile,
        '--compare-with', 'normal', '--depth', '0');
    like(
        $result -> {output},
        qr/Invalid\sInstagram\shandle/xms,
        'a hostile main handle is refused in a comparison'
    );

    $result = run_fair_in($workspace, '--username', 'normal',
        '--compare-with', $hostile, '--depth', '0');
    like(
        $result -> {output},
        qr/Invalid\sInstagram\shandle/xms,
        'a hostile compared handle is refused'
    );

    $result = run_fair_in($workspace, '--username', $hostile, '--depth', '0');
    like(
        $result -> {output},
        qr/Invalid\sInstagram\shandle/xms,
        'a hostile handle is refused for a single profile'
    );

    $result =
      run_fair_in($workspace, '--username', 'caf' . $E_ACUTE, '--depth', '0');
    like(
        $result -> {output},
        qr/Invalid\sInstagram\shandle/xms,
        'only ASCII letters make a handle'
    );

    my @pages = (
        glob(File::Spec -> catfile($workspace, '*.html')),
        glob(File::Spec -> catfile($workspace, 'data', '*.html')),
    );
    is_deeply(\@pages, [], 'no page is written for a refused handle');
};

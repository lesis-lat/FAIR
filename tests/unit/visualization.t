#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../lib";

use English qw(-no_match_vars);
use File::Spec;
use JSON::PP;
use Readonly;
use Test::More;

use FAIR::Cache qw(new_graph graph_add_node);
use FAIR::Component::Profile::Build;
use FAIR::Handle qw(is_valid_handle normalize_handle);
use FAIR::Test::Directory;
use FAIR::Visualization qw(generate_html render_html_document);

our $VERSION = '0.1.0';

Readonly my $LINE_SEPARATOR      => chr 0x2028;
Readonly my $PARAGRAPH_SEPARATOR => chr 0x2029;
Readonly my $E_ACUTE             => chr 0xE9;
Readonly my $TOO_LONG            => 31;

plan tests => 6;

sub embedded_payload {
    my ($html) = @_;

    my ($data) = $html =~ m{"application/json">(.*?)</script>}xms;
    return ($data, JSON::PP -> new -> decode($data));
}

sub closing_script_tags {
    my ($html) = @_;

    my @tags = $html =~ m{</script}gixms;
    return scalar @tags;
}

sub page_for {
    my ($main_user, $full_name) = @_;

    my $graph = new_graph(directed => 1);
    graph_add_node($graph, $main_user, {full_name => $full_name});
    return render_html_document({graph => $graph, cache => {}}, $main_user);
}

my $plain_html = page_for('alice', 'Alice');

subtest 'a hostile display name stays inside the data' => sub {
    plan tests => 5;

    my $hostile_name = '</script><svg/onload=alert(1)>';
    my $html         = page_for('alice', $hostile_name);
    my ($data, $payload) = embedded_payload($html);

    is(
        closing_script_tags($html),
        closing_script_tags($plain_html),
        'only the template closes its scripts'
    );
    unlike($html, qr{</script><svg}xms, 'the name never closes the script');
    unlike($data, qr{[<>&]}xms, 'no raw markup character reaches the data');
    is($payload -> {nodes}[0]{full_name},
        $hostile_name, 'the name decodes back exactly as written');
    is($payload -> {nodes}[0]{id}, 'alice', 'the node keeps its handle');
};

subtest 'a hostile main user stays inside the data' => sub {
    plan tests => 5;

    my $hostile_user = q{x';alert(1);'</script>};
    my $html         = page_for($hostile_user, 'X');
    my ($data, $payload) = embedded_payload($html);

    is(
        closing_script_tags($html),
        closing_script_tags($plain_html),
        'the handle adds no closing script tag'
    );
    is($payload -> {main_user},
        $hostile_user, 'the handle decodes back exactly as written');
    unlike($html, qr{=\s*'x';alert}xms,
        'the handle never lands in a JavaScript string literal');
    my ($title) = $html =~ m{<title>(.*?)</title>}xms;
    unlike($title, qr{[<>']}xms, 'the handle is escaped in the title');
    like(
        $title,
        qr{x&[#]39;;alert[(]1[)];&[#]39;&lt;/script&gt;}xms,
        'the title shows the handle as text'
    );
};

subtest 'special characters survive the substitution' => sub {
    plan tests => 3;

    my $tricky_name = q{$1 \\1 \\\\ $& @x & "q"}    ## no critic (ValuesAndExpressions::RequireInterpolationOfMetachars)
      . $LINE_SEPARATOR . $PARAGRAPH_SEPARATOR . $E_ACUTE;
    my $html = page_for('alice', $tricky_name);
    my ($data, $payload) = embedded_payload($html);

    is($payload -> {nodes}[0]{full_name},
        $tricky_name, 'dollars, backslashes and separators round trip');
    unlike($data, qr{[\x{2028}\x{2029}]}xms,
        'the line separators are escaped');
    unlike(
        $html,
        qr{__FAIR_(?:DATA|TITLE)__}xms,
        'every placeholder is filled'
    );
};

subtest 'the page is not named after a hostile handle' => sub {
    plan tests => 2;

    my $graph = new_graph(directed => 1);
    graph_add_node($graph, 'dots');

    my $error = q{};
    eval { generate_html({graph => $graph, cache => {}}, '../escape'); 1 }
      or $error = $EVAL_ERROR;
    like(
        $error,
        qr/Invalid\sInstagram\shandle/xms,
        'no file name is built from a hostile handle'
    );

    my $workspace = FAIR::Test::Directory -> new();
    my $output    = File::Spec            -> catfile($workspace, 'page.html');
    is(
        generate_html(
            {graph => $graph, cache => {}},
            q{x';alert(1);'},
            output_file => $output
        ),
        $output,
        'an explicit output file is still honoured'
    );
};

subtest 'only Instagram handles are valid' => sub {
    plan tests => 5;

    ok(is_valid_handle('carol.x_1'), 'letters, digits, dots, underscores');
    ok(!is_valid_handle(q{x';alert(1);'}), 'quotes and parens are refused');
    ok(!is_valid_handle('caf' . $E_ACUTE), 'non ASCII letters are refused');
    ok(!is_valid_handle('a' x $TOO_LONG),  'more than thirty is refused');
    like(
        normalize_handle(q{x';alert(1);'}) -> {error},
        qr/Invalid\sInstagram\shandle/xms,
        'the refusal is explained'
    );
};

subtest 'the profile builder refuses a hostile handle' => sub {
    plan tests => 1;

    my $workspace = FAIR::Test::Directory           -> new();
    my $result    = FAIR::Component::Profile::Build -> new(
        [
            '--cache-path' => File::Spec -> catfile($workspace, 'cache.json'),
            '--graph-path' => File::Spec -> catfile($workspace, 'graph.json'),
            '--keys-path'  => File::Spec -> catfile($workspace, 'keys.env'),
            '--username'   => q{x';alert(1);'},
        ]
    );
    is($result, 0, 'nothing is fetched for a hostile handle');
};

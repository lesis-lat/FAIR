package FAIR::Metrics;

use strict;
use warnings;
use Exporter 'import';
use Type::Params    qw(signature);
use Types::Standard qw(Maybe Num Optional Str);

use FAIR::Types qw(TimestampList);
use Readonly;
use Time::Seconds qw(ONE_HOUR);

our $VERSION = '0.1.0';
Readonly my $HALF => 0.5;

our @EXPORT_OK = qw(
  entropy
  temporal_entropy
  burstiness
  transform_burstiness
  fuzzy_low
  fuzzy_high
);

my $entropy_check = signature(positional => [Optional [Maybe [Str]]]);

sub entropy {
    my @arguments = @_;
    my ($text) = $entropy_check ->(@arguments);
    if (!defined $text || $text eq q{}) {
        return 0.0;
    }

    my %counts;
    my @characters = unpack 'U*', $text;
    for my $character (@characters) {
        $counts{$character}++;
    }
    my $length = length $text;
    my $sum    = 0.0;

    for my $count (values %counts) {
        my $p = $count / $length;
        $sum += $p * (_log2($p));
    }

    return -$sum;
}

my $temporal_entropy_check =
  signature(positional => [Optional [Maybe [TimestampList]]]);

sub temporal_entropy {
    my @arguments = @_;
    my ($timestamps) = $temporal_entropy_check ->(@arguments);
    if (!$timestamps) {
        return 0.0;
    }

    my %counts;
    for my $ts (@{$timestamps}) {
        if (!defined $ts) {
            next;
        }
        my $hour = $ts -> hour;
        $counts{$hour}++;
    }

    my $total = 0;
    for my $count (values %counts) {
        $total += $count;
    }
    if ($total == 0) {
        return 0.0;
    }

    my $sum = 0.0;
    for my $count (values %counts) {
        my $p = $count / $total;
        $sum += $p * _log2($p);
    }

    return -$sum;
}

my $burstiness_check =
  signature(positional => [Optional [Maybe [TimestampList]]]);

sub burstiness {
    my @arguments = @_;
    my ($timestamps) = $burstiness_check ->(@arguments);
    if (!$timestamps) {
        return 0.0;
    }

    my @moments = grep { defined } @{$timestamps};
    if (@moments < 2) {
        return 0.0;
    }

    my @intervals;
    my $previous_timestamp = $moments[0];
    for my $current_timestamp (@moments[1 .. $#moments]) {
        my $seconds =
          $current_timestamp -> epoch - $previous_timestamp -> epoch;
        push @intervals, $seconds / ONE_HOUR;
        $previous_timestamp = $current_timestamp;
    }

    my $mean = _mean(@intervals);
    my $std  = _stddev(\@intervals, $mean);
    my $den  = $std + $mean;

    if ($den == 0.0) {
        return 0.0;
    }
    return ($std - $mean) / $den;
}

my $transform_burstiness_check = signature(positional => [Num]);

sub transform_burstiness {
    my @arguments = @_;
    my ($value) = $transform_burstiness_check ->(@arguments);
    return 1 - (($value + 1) / 2);
}

my $fuzzy_low_check =
  signature(
    positional => [Num, Optional [Maybe [Num]], Optional [Maybe [Num]]]);

sub fuzzy_low {
    my @arguments = @_;
    my ($value, $lower_bound, $upper_bound) = $fuzzy_low_check ->(@arguments);
    if (!defined $lower_bound) {
        $lower_bound = 0.0;
    }
    if (!defined $upper_bound) {
        $upper_bound = $HALF;
    }

    if ($value <= $lower_bound) {
        return 1.0;
    }
    if ($value >= $upper_bound) {
        return 0.0;
    }
    return ($upper_bound - $value) / ($upper_bound - $lower_bound);
}

my $fuzzy_high_check =
  signature(
    positional => [Num, Optional [Maybe [Num]], Optional [Maybe [Num]]]);

sub fuzzy_high {
    my @arguments = @_;
    my ($value, $lower_bound, $upper_bound) =
      $fuzzy_high_check ->(@arguments);
    if (!defined $lower_bound) {
        $lower_bound = $HALF;
    }
    if (!defined $upper_bound) {
        $upper_bound = 1.0;
    }

    if ($value <= $lower_bound) {
        return 0.0;
    }
    if ($value >= $upper_bound) {
        return 1.0;
    }
    return ($value - $lower_bound) / ($upper_bound - $lower_bound);
}

sub _mean {
    my @values = @_;
    my $sum    = 0.0;
    for my $value (@values) {
        $sum += $value;
    }
    return $sum / scalar @values;
}

sub _stddev {
    my ($values, $mean) = @_;
    my $variance = 0.0;
    for my $value (@{$values}) {
        $variance += ($value - $mean)**2;
    }
    $variance /= scalar @{$values};
    return sqrt $variance;
}

sub _log2 {
    my ($x) = @_;
    return log($x) / log 2;
}

1;

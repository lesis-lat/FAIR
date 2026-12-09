requires 'HTTP::Tiny', '== 0.096';
requires 'JSON::PP', '== 4.18';
requires 'Getopt::Long', '== 2.58';
requires 'FindBin', '== 1.54';
requires 'Readonly', '== 2.05';
requires 'Time::Piece', '== 1.41';
requires 'Type::Tiny', '== 2.010001';

on 'test' => sub {
    requires 'Test::Exception', '== 0.43';
    requires 'Test::More', '== 1.302225';
};

on 'develop' => sub {
    requires 'Perl::Critic', '== 1.156';
    requires 'Perl::Tidy', '== 20250912';
    requires 'Devel::Cover', '== 1.52';
    requires 'Devel::Mutator', '== 0.03';
};

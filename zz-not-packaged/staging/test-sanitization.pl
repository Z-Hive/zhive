#!/usr/bin/perl

use lib '/usr/src/redmirror-git/staging/base/usr/lib64/perl5/vendor_perl/';
use warnings;
use strict;

use Redmirror;
use Redmirror::VM;

my $vm = Redmirror::VM->new(name => 'foo', disks => [], config => '/beer');

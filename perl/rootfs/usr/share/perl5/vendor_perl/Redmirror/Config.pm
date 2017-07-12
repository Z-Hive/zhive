# Copyright (C) 2014-2017 eWheeler, Inc. <copyright@o.ewheeler.net>
#
# This file is part of Redmirror.
#
# Redmirror is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Redmirror is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with Redmirror.  If not, see <http://www.gnu.org/licenses/>.

package Redmirror::Config;
use parent 'Redmirror::Object';

use strict;
use warnings;

use Redmirror::Exception;

use JSON;
use Storable 'dclone';

our $AUTOLOAD;

sub _class_vars
{
	return {
		config	=> 'HASH',
	};
}

our $global_config = {
	lvm =>  {
			pool_default			=> undef,
		},
	gpg => {},
	drbd => {
			al_stripes				=> 1,
			al_stripe_size_kb		=> 64,
		},
	limits => {
			concurrent_starts		=> 4,
			concurrent_shutdowns	=> 4,
			concurrent_migrations	=> 4,
		},
	legacy_bash => {
			MIGRATION_SEMAPHORE		=> '/var/run/resource-agents/redmirror-migration-limit.sem',
			GPG_DAEMON_FILE			=> '/dev/shm/gpg.sh',
			GPG_KEY_DIR				=> '/var/lib/redmirror/shared/key/luks',
			LOCAL_THINMETA_DIR		=> '/var/lib/redmirror/thinmeta',
			THINDUMP_REGEX			=> '(^\d{4}(-\d{2}){5})',
			FREE_SWAP_DIVISOR		=> 3,
			CONCURRENT_MIGRATIONS	=> sub {},
		}
};

sub new
{
	my ($class, %args) = @_;

	$args{config_file} //= '/etc/redmirror/redmirror.conf.json';

	my $json;
	if (open(my $fh, '<', $args{config_file})) {
		while (defined(my $line = <$fh>)) {
			next if ($line =~ /^\s*#/);
			$json .= $line;
		}
		close($fh);
	}
	else {
		throw("Failed to open $args{config_file}: $!");
	}

	my $file_conf = from_json($json);

	my $conf = dclone($global_config);
	_hash_merge($file_conf, $conf);

	return $class->SUPER::new(config => $conf);
}

sub _hash_merge
{
	my ($src, $dst) = @_;

	foreach my $key (keys(%$src)) {
		if (!exists($dst->{$key})) {
			throw("Key $key=$src->{$key} is not a defined configuration value.");
		}

		if (ref($src->{$key}) eq 'HASH') {
			if (ref($dst->{$key}) ne 'HASH') {
				throw("1 Unsupported data type for $key=$src->{$key}");
			}
			_hash_merge($src->{$key}, $dst->{$key});
		}
		elsif (ref($src->{$key})) {
			throw("Values cannot be a reference: $key=$src->{$key}");
		}
		else {
			if (ref($dst->{$key})) {
				my $ref = ref($dst->{$key});
				throw("Expected reference $ref, but instead got $key=$src->{$key}");
			}
			$dst->{$key} = $src->{$key};
		}
	}
}

sub AUTOLOAD {
	our $depth;	BEGIN { $depth = 0; }

	$depth++;

	if ($depth > 100) {
		print STDERR "FATAL: Deep recursion calling $AUTOLOAD via AUTOLOAD.\n";
		exit 1;
	}

	my $self = shift;

	my $function = $AUTOLOAD;
	$function =~ s/.*:://;

	my $config = $self->{config};

	if (! defined($config) || ! defined($config->{$function})) {
		$self->throw("Cannot find config for $function.");
	}

	my $ret;
	my $val = $config->{$function};
	if (ref($val) eq 'HASH') {
		$ret = Redmirror::Config->new(config => $val);
	}
	elsif (ref($val) eq 'CODE') {
		$ret = $val->();
	}
	elsif (ref($val) eq 'ARRAY') {
		$ret = $val;
	}
	elsif (ref($val)) {
		$self->throw("Reference of $val is unsupported.");
	}
	else {
		$ret = $val;
	}

	$depth--;

	return $ret;
}

sub DESTROY { }

1;
__END__

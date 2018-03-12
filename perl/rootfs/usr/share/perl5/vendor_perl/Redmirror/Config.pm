# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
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

# Do not $self->throw() in this class. If it throws remotely, then
# the config will need to serialize in order to return the response to
# the client. Since configs are mostly global, a simple classless throw
# is sufficient.

use constant _DEFAULT_CONFIG_FILE => '/etc/redmirror/redmirror.conf';

# These are the configuration defaults that Redmirror will used. They
# can be overridden either by modifying /etc/redmirror/redmirror.conf
# or by creating a configuration object specifying config_file like so:
#   Redmirror::Config->new(config_file => '/path/to/config.json').
our $global_config = {
	lvm =>  {
		pool_default			=> undef,
	},
	libvirt => {
		migration => {
			transport			=> 'tcp-connect', # Supports 'tcp-connect' or 'ssh-tunnelled'
			live				=> 1,
#			bw_limit_mb			=> 0,
		},
	},
	gpg => {
		daemon_file				=> '/dev/shm/gpg.sh',
	},
	drbd => {
		al_stripes				=> 1,
		al_stripe_size_kb		=> 64,
		first_port				=> 7101,
		first_minor				=> 101,
	},
	ocf => {
		op => {
			monitor => {
				interval		=> 10,
				timeout			=> 300,
			},
			start => {
				timeout			=> 120,
			},
			stop => {
				timeout			=> 300,
			},
			migrate_to => {
				timeout			=> 600,
				on_fail			=> 'block',
			},
			migrate_from => {
				timeout			=> 600,
			},
		},
	},
	limits => {
		concurrent_starts		=> 4,
		concurrent_shutdowns	=> 4,
		concurrent_migrations	=> 4,
		drbd_reconnect => {
			parallel			=> 3,
			max_tries			=> 3,
			timeout				=> 30,
			up_timeout			=> 900,
		},
	},
	paths => {
		etc						=> '/etc/redmirror/',
		gpg	=> {
			key_dir				=> '/var/lib/redmirror/shared/keys/luks/',
		},
		groups					=> '/etc/redmirror/groups/',
		templates				=> '/etc/redmirror/templates/',
		varrun					=> '/var/run/redmirror/',
		varlib					=> '/var/lib/redmirror/',
		shared					=> '/var/lib/redmirror/shared/',
		snapshots				=> '/var/lib/redmirror/shared/snapshots/',
		cache					=> '/var/cache/redmirror/',
		logs					=> '/var/log/redmirror/',
		libvirt => { 
			qemu				=> '/etc/libvirt/qemu/'
		},
	},
	perms => {
		snapshot_user			=> 'redmirror',
		snapshot_group			=> 'redmirror',
		snapshot_umask			=> 007,
	},
	legacy_bash => {
		MIGRATION_SEMAPHORE		=> '/var/run/resource-agents/redmirror-migration-limit.sem',
		GPG_USER				=> '',
		GPG_DAEMON_FILE			=> '/dev/shm/gpg.sh',
		GPG_KEY_DIR				=> '/var/lib/redmirror/shared/keys/luks',
		LOCAL_THINMETA_DIR		=> '/var/lib/redmirror/thinmeta',
		THINDUMP_REGEX			=> '(^\d{4}(-\d{2}){2}_\d{2}(-\d{2}){2})',
		FREE_SWAP_DIVISOR		=> 3,
		CONCURRENT_MIGRATIONS	=> 4,
	}
};

our $AUTOLOAD;

################################################################################
### Redmirror Internal Methods #################################################
################################################################################

sub _class_vars
{
	return {
		config_hash => 'HASH',
	};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	require JSON::Relaxed;

	my ($class, %args) = @_;

	# If a config_hash is being passed, use it verbatim.
	if ($args{config_hash}) {
		return $class->SUPER::new(%args);
	}

	if (defined($args{config_file}) && ! -e $args{config_file}) {
		throw("Config file $args{config_file} does not exist.");
	}

	# Otherwise, parse the config file and merge it into the global defaults.
	$args{config_file} //= _DEFAULT_CONFIG_FILE;

	my $conf = _clone_config($global_config);
	if (-e $args{config_file}) {
		my $json;
		if (open(my $fh, '<', $args{config_file})) {
			local $/;
			$json = <$fh>;
			close($fh);
		}
		else {
			throw("Failed to open $args{config_file}: $!");
		}
		
		my $file_conf = JSON::Relaxed::from_rjson($json);
		if ($JSON::Relaxed::err_id) {
			throw("$args{config_file}: $JSON::Relaxed::err_id: $JSON::Relaxed::err_msg");
		}

		_merge_config($file_conf, $conf);
	}

	return $class->SUPER::new(config_hash => $conf);
}

################################################################################
### Class Internal Methods #####################################################
################################################################################

# Recursively clone the passed reference. If the reference is a CODE ref,
# then run the function and use its result in place of the CODE ref.
sub _clone_config
{
	my $x = shift;

	if (!ref($x)) {
		return $x;
	}
	elsif (ref($x) eq 'HASH') {
		my %h;
		foreach my $k (keys %$x) {
			$h{$k} = _clone_config($x->{$k});
		}
		return \%h;
	}
	elsif (ref($x) eq 'ARRAY') {
		my @a;
		foreach my $e (@$x) {
			push(@a, _clone_config($e));
		}
		return \@a;
	}
	elsif (ref($x) eq 'CODE') {
		return $x->();
	}
	else {
		throw("Unsupported reference for clone: " . ref($x));
	}
}

# Merge the configuration defined in $src into $dst. The destination must
# be populated with default values. Overwrited values from the source will
# only be used if the (reference) type matches the destination.
sub _merge_config
{
	my ($src, $dst) = @_;

	foreach my $key (keys(%$src)) {
		if (!exists($dst->{$key})) {
			throw("Key $key=$src->{$key} is not a defined configuration value.");
		}

		if (ref($src->{$key}) eq 'HASH') {
			if (ref($dst->{$key}) ne 'HASH') {
				throw("Unsupported data type for $key=$src->{$key}");
			}
			_merge_config($src->{$key}, $dst->{$key});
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

# This is called by the autoloaded, however this could be called by
# helper functions that bypass the autoloader if that is ever useful
# for performance. If the element being requested ($x) is in the config,
# then either return it or new Redmirror::Config reference.
sub _fetch_config
{
	my ($arg0, $x) = @_;

	our $global_self //= Redmirror::Config->new();
	my $self;
	if (!ref($arg0)) {
		$self = $global_self;
	}
	else {
		$self = $arg0;
	}

	my $config = $self->{config_hash};

	if (! defined($config) || ! exists($config->{$x})) {
		throw("Cannot find config for $x.");
	}

	my $ret;
	my $val = $config->{$x};

	if (ref($val) eq __PACKAGE__) {
		$ret = $val;
	}
	elsif (ref($val) eq 'HASH') {
		$ret = Redmirror::Config->new(config_hash => $val);
		$config->{$x} = $ret;
	}
	elsif (ref($val) eq 'CODE') {
		$ret = $val->();
	}
	elsif (ref($val) eq 'ARRAY') {
		$ret = $val;
	}
	elsif (ref($val)) {
		throw("Reference of $val is unsupported.");
	}
	else {
		$ret = $val;
	}

	return $ret;
}

sub _json_defaults
{
	require JSON;

	my $json = JSON->new->allow_nonref();

	return $json->pretty->canonical(1)->encode( $global_config );
}

# Enable the calling of configuration parameters like so:
#   Redmirror::Config->drbd->al_stripes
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

	my $ret = $self->_fetch_config($function);

	$depth--;

	return $ret;
}

sub DESTROY { }

1;
__END__

=head1 NAME

Redmirror::Config - Manage Redmirror's configuration

=head1 SYNOPSIS

    use Redmirror::Config;

    my $concurrent_starts = Redmirror::Config->limits->concurrent_starts();

=head2 Parent

L<Redmirror::Object>

=head2 Methods

=over 4

=item AUTOLOAD

The way that Redmirror::Config works is by using AUTOLOAD to decend
Redmirror's configuration. Each configuration item is autoloaded as a
method and can be chained to go deeper in the configuration tree. For
example, to get { lvm => { pool_default => 'default_pool_name' } },
you would issue Redmirror::Config->lvm->pool_default().

Currently the configuration tree, including default values, looks likes
this as a Perl hash, but redmirror.conf is respresented in JSON (Note
that JSON requires escaping '\' as '\\'):

=begin text
{
	lvm =>  {
		pool_default			=> undef,
	},
	libvirt => {
		migration => {
			transport			=> 'tcp-connect', # Supports 'tcp-connect' or 'ssh-tunnelled'
			live				=> 1,
#			bw_limit_mb			=> 0, # Not yet implemented
		},
	},
	gpg => {},
	drbd => {
		al_stripes				=> 1,
		al_stripe_size_kb		=> 64,
		first_port				=> 7101,
		first_minor				=> 101,
	},
	ocf => {
		op => {
			monitor => {
				interval		=> 10,
				timeout			=> 300,
			},
			start => {
				timeout			=> 120,
			},
			stop => {
				timeout			=> 300,
			},
			migrate_to => {
				timeout			=> 600,
				on_fail			=> 'block',
			},
			migrate_from => {
				timeout			=> 600,
			},
		},
	},
	limits => {
		concurrent_starts		=> 4,
		concurrent_shutdowns	=> 4,
		concurrent_migrations	=> 4,
		drbd_reconnect => {
			parallel			=> 3,
			max_tries			=> 3,
			timeout				=> 30,
			up_timeout			=> 900,
		},
	},
	paths => {
		etc						=> '/etc/redmirror/',
		groups					=> '/etc/redmirror/groups/',
		templates				=> '/etc/redmirror/templates/',
		varrun					=> '/var/run/redmirror/',
		varlib					=> '/var/lib/redmirror/',
		shared					=> '/var/lib/redmirror/shared/',
		snapshots				=> '/var/lib/redmirror/shared/snapshots/',
		cache					=> '/var/cache/redmirror/',
		logs					=> '/var/log/redmirror/',
		libvirt => { 
			qemu				=> '/etc/libvirt/qemu/'
		},
	},
	perms => {
		snapshot_user			=> 'redmirror',
		snapshot_group			=> 'redmirror',
		snapshot_umask			=> 007,
	},
	legacy_bash => {
		MIGRATION_SEMAPHORE		=> '/var/run/resource-agents/redmirror-migration-limit.sem',
		GPG_USER				=> '',
		GPG_DAEMON_FILE			=> '/dev/shm/gpg.sh',
		GPG_KEY_DIR				=> '/var/lib/redmirror/shared/keys/luks',
		LOCAL_THINMETA_DIR		=> '/var/lib/redmirror/thinmeta',
		THINDUMP_REGEX			=> '(^\d{4}(-\d{2}){2}_\d{2}(-\d{2}){2})',
		FREE_SWAP_DIVISOR		=> 3,
		CONCURRENT_MIGRATIONS	=> 4,
	}
};
=end text

=back

# Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>
#
# eWheeler, Inc. dba Linux Global has been in business since 2007, with
# Linux experience dating to 1996. We design redundant high-availability
# infrastructure for businesses and excel at complicated systems
# automation. Linux Global provides Linux support, security hardening,
# migrations, upgrades, and disaster-recovery planning for both cloud
# and private servers.  Call for support or service: 888-LINUX26
# <tel:+18885468926>
#
# This file is part of ZHive.
#
# ZHive is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# ZHive is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with ZHive.  If not, see <http://www.gnu.org/licenses/>.

package ZHive::Config;
use parent 'ZHive::Object';

use strict;
use warnings;

use Sys::Syslog qw(:macros);

# If any use statement also loads ZHive::Config, then it must
# "require ZHive::Config" where it is used to defer loading so
# that there is not a cycle.
use ZHive::Common qw(read_json);
use ZHive::Exception;

# Do not $self->throw() in this class. If it throws remotely, then
# the config will need to serialize in order to return the response to
# the client. Since configs are mostly global, a simple classless throw
# is sufficient.

use constant _DEFAULT_CONFIG_FILE => '/etc/zhive/zhive.conf';

# These are the configuration defaults that ZHive will used. They
# can be overridden either by modifying /etc/zhive/zhive.conf
# or by creating a configuration object specifying config_file like so:
#   ZHive::Config->new(config_file => '/path/to/config.json').
our $global_config = {
	api => {
		hosts 					=> [],
	},
	pool =>  {
		default					=> undef,
	},
	dm => {
		sqlite					=> '/etc/zhive/dm-thin.sqlite',
	},
	libvirt => {
		migration => {
			transport			=> 'tcp-connect', # Supports 'tcp-connect' or 'ssh-tunnelled'
			live				=> 1,
#			bw_limit_mb			=> 0,
		},
	},
	gpg => {
		default_user			=> 'zhive',
		daemon_file				=> '/var/run/zhive/gpg.sh',
		pinentry				=> '/usr/bin/pinentry-zhive',
		keyless					=> 0
	},
	luks => {
		hash					=> undef,
		cipher					=> undef,
		'key-size'				=> undef,
		'iter-time'				=> 10, # (2^128) / 10 seconds is still a long time
		'use-random'			=> 0,
	},
	corosync => {
		authkey					=> '/etc/corosync/authkey',
		config					=> '/etc/corosync/corosync.conf',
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
	semaphores => {
#		concurrent_starts		=> 4, # Concurrent starts need guest integration to know
#										when a VM is booted.
		concurrent_shutdowns	=> 4,
		concurrent_migrations	=> 4,
	},
	limits => {
		drbd_reconnect => {
			parallel			=> 10,
			max_tries			=> 3,
			timeout				=> 30,
			up_timeout			=> 900,
		},
	},
	logging => {
		level					=> LOG_INFO
	},
	thinmeta => {
		regex					=> '(^\d{4}(-\d{2}){2}_\d{2}(-\d{2}){2})',
	},
	paths => {
		etc						=> '/etc/zhive/',
		gpg => {
			config_dir			=> '/var/lib/zhive/shared/luks/configs/',
			key_dir				=> '/var/lib/zhive/shared/luks/keys/',
		},
		cache					=> '/var/cache/zhive/',
		varlib					=> '/var/lib/zhive/',
		shared					=> '/var/lib/zhive/shared/',
		groups					=> '/var/lib/zhive/shared/groups/',
		templates				=> '/var/lib/zhive/shared/templates/',
		thinmeta				=> '/var/lib/zhive/thinmeta/',
		snapshots				=> '/var/lib/zhive/shared/snapshots/',
		logs					=> '/var/log/zhive/',
		varrun					=> '/var/run/zhive/',
		libvirt => { 
			qemu				=> '/etc/libvirt/qemu/'
		},
	},
	perms => {
		user					=> 'zhive',
		group					=> 'zhive',
		umask					=> 007,
	},
	guest => {
		# Tags for which the freeze command includes a MySQL read lock.
		# Snapshots with other tags (e.g. hourly) will still run sync.
		mysql_freeze_tags		=> ['daily', 'weekly', 'monthly', 'yearly'],
		# Seconds to wait for the guest agent to respond to freeze/thaw.
		freeze_timeout			=> 15,
	},
};

our $AUTOLOAD;

################################################################################
### ZHive Internal Methods #####################################################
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

	if (-e $args{config_file} && -s $args{config_file}) {
		my $file_conf = read_json($args{config_file});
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
			throw("Key $key=$src->{$key} is not a defined configuration value.", data => $src);
		}

		if (ref($src->{$key}) eq 'HASH') {
			if (ref($dst->{$key}) ne 'HASH') {
				throw("Unsupported data type for $key=$src->{$key}");
			}
			_merge_config($src->{$key}, $dst->{$key});
		}
		elsif (ref($src->{$key}) && ref($src->{$key}) ne 'ARRAY') {
			throw("Values cannot be a reference: $key=$src->{$key}");
		}
		else {
			if (ref($dst->{$key}) && ref($src->{$key}) ne 'ARRAY') {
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
# then either return it or new ZHive::Config reference.
sub _fetch_config
{
	my ($arg0, $x) = @_;

	our $global_self //= ZHive::Config->new();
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
		$ret = ZHive::Config->new(config_hash => $val);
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
#   ZHive::Config->drbd->al_stripes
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

	if (ref($ret) eq 'ARRAY') {
		return @$ret if wantarray;
		return $ret->[0];
	}

	return $ret;
}

sub DESTROY { }

1;

__END__

=head1 NAME

ZHive::Config - Manage ZHive's configuration

=head1 SYNOPSIS

    use ZHive::Config;

    my $default_pool = ZHive::Config->pool->default();

=head2 Parent

L<ZHive::Object>

=head2 Methods

=over 4

=item AUTOLOAD

The way that ZHive::Config works is by using AUTOLOAD to decend
ZHive's configuration. Each configuration item is autoloaded as a
method and can be chained to go deeper in the configuration tree. For
example, to get { pool => { default => 'default_pool_name' } },
you would issue ZHive::Config->pool->default().

The default configuration file is /etc/zhive/zhive.conf

Currently the configuration tree, including default values, looks likes
this as a Perl hash, but zhive.conf is respresented in JSON (Note
that JSON requires escaping '\' as '\\'):

=begin text

{
	api => {
		hosts 					=> [],
	},
	pool =>  {
		default					=> undef,
	},
	dm => {
		sqlite					=> '/etc/zhive/dm-thin.sqlite',
	},
	libvirt => {
		migration => {
			transport			=> 'tcp-connect', # Supports 'tcp-connect' or 'ssh-tunnelled'
			live				=> 1,
#			bw_limit_mb			=> 0,
		},
	},
	gpg => {
		default_user			=> 'zhive',
		daemon_file				=> '/var/run/zhive/gpg.sh',
		pinentry				=> '/usr/bin/pinentry-zhive',
		keyless					=> 0
	},
	luks => {
		hash					=> undef,
		cipher					=> undef,
		'key-size'				=> undef,
		'iter-time'				=> 10, # (2^128) / 10 seconds is still a long time
		'use-random'			=> 0,
	},
	corosync => {
		authkey					=> '/etc/corosync/authkey',
		config					=> '/etc/corosync/corosync.conf',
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
	semaphores => {
#		concurrent_starts		=> 4, # Concurrent starts need guest integration to know
#										when a VM is booted.
		concurrent_shutdowns	=> 4,
		concurrent_migrations	=> 4,
	},
	limits => {
		drbd_reconnect => {
			parallel			=> 10,
			max_tries			=> 3,
			timeout				=> 30,
			up_timeout			=> 900,
		},
	},
	log => {
		level					=> LOG_INFO
	},
	thinmeta => {
		regex					=> '(^\d{4}(-\d{2}){2}_\d{2}(-\d{2}){2})',
	},
	paths => {
		etc						=> '/etc/zhive/',
		gpg	=> {
			config_dir			=> '/var/lib/zhive/shared/luks/configs/',
			key_dir				=> '/var/lib/zhive/shared/luks/keys/',
		},
		cache					=> '/var/cache/zhive/',
		varlib					=> '/var/lib/zhive/',
		shared					=> '/var/lib/zhive/shared/',
		groups					=> '/var/lib/zhive/shared/groups/',
		templates				=> '/var/lib/zhive/shared/templates/',
		thinmeta				=> '/var/lib/zhive/thinmeta/',
		snapshots				=> '/var/lib/zhive/shared/snapshots/',
		logs					=> '/var/log/zhive/',
		varrun					=> '/var/run/zhive/',
		libvirt => { 
			qemu				=> '/etc/libvirt/qemu/'
		},
	},
	perms => {
		user					=> 'zhive',
		group					=> 'zhive',
		umask					=> 007,
	},
	guest => {
		mysql_freeze_tags		=> ['daily', 'weekly', 'monthly', 'yearly'],
		freeze_timeout			=> 15,
	},
}

=end text

=back

=head1 AUTHOR

Originally written at eWheeler, Inc. dba Linux Global by Daniel Wheeler
and Eric Wheeler.


=head1 COPYRIGHT

Copyright (C) 2014-2027 eWheeler, Inc. <https://www.linuxglobal.com/>

eWheeler, Inc. dba Linux Global has been in business since 2007, with
Linux experience dating to 1996. We design redundant high-availability
infrastructure for businesses and excel at complicated systems
automation. Linux Global provides Linux support, security hardening,
migrations, upgrades, and disaster-recovery planning for both cloud
and private servers.  Call for support or service: 888-LINUX26
<tel:+18885468926>

This file is part of ZHive.

ZHive is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

ZHive is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with ZHive.  If not, see <http://www.gnu.org/licenses/>.
=cut

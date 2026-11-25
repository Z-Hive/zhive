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

package ZHive::Device::Disk::DM::LUKS;
use parent 'ZHive::Device::Disk::DM';

use strict;
use warnings;

no warnings 'redefine';

use ZHive;
use ZHive::Common;
use ZHive::Config;
use ZHive::Exception;
use ZHive::Lock::DLM;

use File::Copy;
use POSIX qw(SIGALRM);

################################################################################
### ZHive Internal Methods #####################################################
################################################################################

sub _class_vars_serializable
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars_serializable() },
		name	=> 'name_t',
		keyfile	=> 'path_t',
		ll_dev	=> 'zhive_disk_t'
	};
}

sub _class_vars
{
	my $self = shift;

	return {
		%{ $self->SUPER::_class_vars() },
	};
}

################################################################################
### Class Methods ##############################################################
################################################################################

sub new
{
	my ($class, %args) = @_;

	if (defined($args{ll_dev})) {
		if (! ref($args{ll_dev})) {
			$args{ll_dev} = ZHive::Device::Disk->detect(path => $args{ll_dev});
		}

		my $ll_dev_name = $args{ll_dev}->get_name();
		my ($date, $tag, $name);

		if (ZHive::Device::Disk::_snapshot_name_valid($ll_dev_name)) {
			($date, $tag, $name) = ZHive::Device::Disk::_snapshot_name_parse($ll_dev_name);
		}
		else {
			$name = $ll_dev_name;
		}

		$args{name} = $ll_dev_name;

		$args{path} = "/dev/mapper/$args{name}-luks";
	}
	elsif (defined($args{path})) {
		$args{name} = $args{path};
		$args{name} =~ s!^.*/!!; # basename
		$args{name} =~ s!-luks$!!;
	}
	elsif (defined($args{name})) {
		$args{name} =~ s!-luks$!!;
		$args{path} = "/dev/mapper/$args{name}-luks";
	}
	else {
		throw("You must specified either of ll_dev, name, or path to instantiate a LUKS object.");
	}

	return $class->SUPER::new(%args);
}

our @luks;
sub list
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		$opts = shift(@args);
	}

	my %filters = @args;

	my $get_orphans = delete($filters{orphans});
	my $snap_date = delete($filters{snap_date});
	my $snap_tag = delete($filters{snap_tag});
	my $snap_name = delete($filters{snap_name});
	my $snap_date_min = delete($filters{snap_date_min});
	my $snap_date_max = delete($filters{snap_date_max});

	if ($snap_date && ! ref($snap_date)) {
		$snap_date = ZHive::Date->new(date => $snap_date);
	}
	if ($snap_date_min && ! ref($snap_date_min)) {
		$snap_date_min = ZHive::Date::Partial->new(date => $snap_date_min);
	}
	if ($snap_date_max && ! ref($snap_date_max)) {
		$snap_date_max = ZHive::Date::Partial->new(date => $snap_date_max);
	}

	my $is_snapshot = (
		$class eq __PACKAGE__ . '::Snapshot' ||
		defined($snap_date) ||
		defined($snap_date_min) ||
		defined($snap_date_max) ||
		defined($snap_tag) ||
		defined($snap_name)
	);

	my $base_groupdir = ZHive::Config->paths->groups() . '/luks';

	my $c = __PACKAGE__;
	if ($is_snapshot) {
		$c .= '::Snapshot';
	}

	@luks = $c->_get_luks() if ! @luks;

	my $luks;
	foreach my $l (@luks) {
		my $name = $l->get_name();
		$snap_name =~ s!-luks$!!;

		my @snapshot = eval { ZHive::Device::Disk::_snapshot_name_parse($name) };
		undef($@);
		if ($is_snapshot) {
			if (scalar(@snapshot) == 3) {
				my $match = ZHive::Device::Disk::_snapshot_name_match({
						date => $snap_date,
						tag => $snap_tag,
						name => $snap_name,
						date_min => $snap_date_min,
						date_max => $snap_date_max
					},
					$name);

				if ($match) {
					$luks->{$name} = $l;
				}
			}
		}
		else {
			$luks->{$name} = $l;
		}
	}

	my $h;
	foreach my $filter (keys(%filters)) {
		next unless @{ $filters{$filter} };
		$h->{$filter} = {
			input => [ keys(%{ { map { $luks->{$_}->{$filter} => 1 } keys(%$luks) } }) ],
			filter => $filters{$filter},
			groupdir => "$base_groupdir/$filter",
			noun => 'LUKS',
			%$opts
		};
	}

	my @ret;
	foreach my $l (option_filter($h, (values(%$luks)))) {
		push(@ret, $l);
	}

	 if (wantarray) {
		 return sort { $a->{name} cmp $b->{name} } @ret;
	 }
	 elsif (@ret > 1) {
		 throw("More than one match found but caller expected single result.");
	 }
	 else {
		 return $ret[0];
	 }
}

sub _get_luks
{
	my $class = shift;

	my $luks_dir;
	my $is_snapshot = 0;
	if ($class eq __PACKAGE__) {
		$luks_dir = ZHive::Config->paths->gpg->config_dir();
	}
	else {
		$is_snapshot = 1;
		$luks_dir = ZHive::Config->paths->snapshots() . '/luks';
	}

	opendir(my $dh, $luks_dir);
	my @confs = sort grep { !/^\.+$/ } readdir($dh);
	close($dh);

	my @luks;
	foreach my $conf (@confs) {
		my $name = $conf;
		$name =~ s!\.json$!!;

		try {
			my $luks = $class->new(name => $name);
			push(@luks, $luks);
		};
		catch {
			undef($@);
		};
	}

	return @luks;
}

sub format
{
	my ($class, @args) = @_;

	my $opts = {};
	if (ref($args[0]) eq 'HASH') {
		    $opts = shift(@args);
	}

	my $ll_dev = shift(@args);

	ZHive::set_gpg_env();

	if (! $ll_dev) {
		throw("Missing required argument ZHive::Device::Disk object.");
	}
	if (! ref($ll_dev)) {
		$ll_dev = ZHive::Device::Disk->detect(path => $ll_dev);
	}
	if (ref($ll_dev) !~ m!^ZHive::Device::Disk!) {
		throw("'" . ref($ll_dev) ."' is not a ZHive::Device::Disk object.");
	}

	my $ll_dev_is_active = $ll_dev->is_active();

	$ll_dev->activate() if not $ll_dev_is_active;

	my $ll_dev_name = $ll_dev->get_name();
	my $ll_dev_path = $ll_dev->get_path();

	if (! -b $ll_dev_path) {
		$ll_dev->deactivate() if not $ll_dev_is_active;
		throw("$ll_dev_path does not exist, cannot format.");
	}

	if (! $opts->{force}) {
		my $dev_info = popen(qw/file --special-files --brief --dereference/, $ll_dev_path);
		chomp($dev_info);

		if ($dev_info ne "data") {
			$ll_dev->deactivate() if not $ll_dev_is_active;
			throw("Device $ll_dev_path has content! Refusing to format without specifying force.");
		}
	}

	my $keydir = ZHive::Config->paths->gpg->key_dir();
	if (! -d $keydir) {
		zhive_mkdir($keydir);
	}

	my ($keyfile, $uuid);
	do {
		$uuid = popen('uuidgen');
		chomp($uuid);

		if (! $uuid) {
			throw("Failed to generate UUID");
		}

		$keyfile = "$keydir/$uuid.gpg";
	} while (-f $keyfile); # We loop in case $uuid is already in use

	my $user = $opts->{gpg_user};
	$user //= ZHive::Config->gpg->default_user();
	if (! defined($user)) {
		$ll_dev->deactivate() if not $ll_dev_is_active;
		throw("Could not determine GPG Agent user. Pass gpg_user or define gpg->default_user in /etc/zhive.conf.");
	}

	my ($out, $err);
	popen3([ [ qw(dd if=/dev/urandom bs=1024 count=1) ], [ qw(base64 --wrap=0) ],
			[ qw(gpg --quiet --batch --encrypt --local-user), $user, '--recipient', $user ] ],
		undef, \$out, \$err);
	my $rc = $?;

	if (($rc >> 8) != 0) {
		$ll_dev->deactivate() if not $ll_dev_is_active;
		throw("Failed to generate key for $ll_dev_name: $err");
	}

	zhive_write($keyfile, $out);

	my $available_options = _get_cryptsetup_opts();
	my $conf_opts = ZHive::Config->luks()->{config_hash};

	my %format_opts;
	my @format_opts;
	foreach my $opt (keys(%$conf_opts)) {
		# Let $opts override configured options.
		$format_opts{$opt} = $opts->{$opt};
		$format_opts{$opt} //= $conf_opts->{$opt};

		if (defined($format_opts{$opt})) {
			push(@format_opts, "--$opt");

			if ($available_options->{$opt}->{type} eq 'variable') {
				push(@format_opts, $format_opts{$opt});
			}
		}
	}

	popen3([ [qw(gpg --quiet --batch --no-tty --decrypt), $keyfile ],
			[ qw(cryptsetup luksFormat --force-password --uuid), $uuid, @format_opts, $ll_dev_path, '-' ] ],
		undef, \$out, \$err);
	$rc = $?;

	if (($rc >> 8) != 0) {
		$ll_dev->deactivate() if not $ll_dev_is_active;
		throw("Failed to luksFormat $ll_dev_name: $err");
	}

	if (! _write_conf($ll_dev_path)) {
		$ll_dev->deactivate() if not $ll_dev_is_active;
		throw("Failed to write to configuration file.");
	}

	_lukslog($ll_dev_name, $uuid, "format");

	$ll_dev->deactivate() if not $ll_dev_is_active;
	return $class->new(path => "/dev/mapper/$ll_dev_name-luks");
}

sub add_password
{
	my ($self, $password) = @_;

	my $ll_dev = $self->get_ll_dev();
	my $ll_dev_is_active = $ll_dev->is_active();
	if (! $ll_dev_is_active) {
		$ll_dev->activate();

		my $tries = 0;
		while (! -d $ll_dev->get_path() && $tries < 5) {
			$tries++;
			select(undef, undef, undef, .1);
		}
	}

	pipe(my $r, my $w);
	my $pid = fork();
	if (! $pid) {
		close($r);
		print $w $password;
		close($w);
		exit;
	}
	close($w);

	my ($out, $err);
	popen3([ [ qw/gpg --quiet --batch --yes --no-tty --decrypt/, $self->get_keyfile() ],
			[ qw/cryptsetup luksAddKey --key-file -/, $ll_dev->get_path(), $r ] ],
		undef, \$out, \$err);
	my $rc = $?;

	waitpid($pid, 0);
	close($r);

	$ll_dev->deactivate() if not $ll_dev_is_active;

	if (($rc >> 8) != 0) {
		$out //= '';
		$err //= '';
		$self->throw("Failed to add password: $out $err");
	}

	_lukslog($self->get_name(), $self->get_uuid(), "addpass");

	return 1;
}

sub activate
{
	my ($self, %opts) = @_;

	my $force = delete($opts{force});

	if (-b $self->get_path()) {
		return 1;
	}

	if (! ZHive::gpg_is_unlocked()) {
		$self->throw("GPG Agent is not unlocked, make sure you run `gpg-unlock` before activating LUKS volumes.");
	}

	my $keyfile = $self->get_keyfile();

	my $remote = delete($opts{remote});
	my ($remote_ip, $remote_path);
	if ($remote) {
		($remote_ip, $remote_path) = split(':', $remote);
		if (! $remote_ip || ! $remote_path) {
			$self->throw("remote was specified, but option is not in the format remote_ip:remote_path");
		}
	}

	my $ll_dev;
	
	if (! $remote) {
		$ll_dev = $self->get_ll_dev();
		if (! $ll_dev) {
			$self->throw("Failed to get lower level device.");
		}
		$ll_dev->activate(force => $force);
	}

	ZHive::set_gpg_env();

	my $available_options = _get_cryptsetup_opts();
	my %default_options = (
		'allow-discards' => 1,
		'perf-same_cpu_crypt' => 1,
		'perf-submit_from_crypt_cpus' => 1
	);

	# If no options are passed, use default options.
	if (! keys(%opts)) {
		%opts = %default_options;
	}

	my @options;
	foreach my $opt (keys(%opts)) {
		if (! $available_options->{$opt}) {
			$self->throw("Unknown option $opt. See `cryptsetup --help` for available options.");
		}

		push(@options, "--$opt");
		if ($available_options->{$opt}->{type} eq 'variable') {
			push(@options, $opts{$opt});
		}
	}

	my $path;
	if ($remote_path) {
		$path = $remote_path;
	}
	else {
		$path = $ll_dev->get_path();
	}

	my ($out, $err);
	popen3([
			[ qw/gpg --quiet --batch --yes --no-tty --decrypt/, $keyfile ],
			[ $remote_ip ? ('ssh', $remote_ip) : (),
				qw/cryptsetup luksOpen/, @options, $path, $self->get_mapper_name(),
				qw/--key-file -/ ]
		],
		undef, \$out, \$err);

	my $rc = $?;
	if (($rc >> 8) != 0) {
		$self->throw("Failed to unlock $path: $err");
	}

	_lukslog($self->get_name(), $self->get_uuid(), "activate");

	return 1;
}

sub deactivate
{
	my $self = shift;

	return 1 unless $self->is_active();

	# Get ll_dev before closing it since we need the volume to be
	# active to get the ll_dev unless there is a JSON config.
	my $ll_dev = $self->get_ll_dev();
	if (! $ll_dev) {
		$self->throw("Failed to get lower level device.");
	}

	my $uuid = $self->get_uuid();

	if (-b $self->get_path()) {
		my ($out, $err, $rc);

		popen3([ qw!cryptsetup luksClose!, $self->get_path() ], undef, \$out, \$err);
		$rc = $?;

		if (($rc >> 8) != 0) {
			$self->throw("Failed to close LUKS volume: $err");
		}
	}

	$ll_dev->deactivate();

	_lukslog($self->get_name(), $uuid, "deactivate");

	return 1;
}

sub resize
{
	my ($self, $size) = @_;

	my $ll_dev = $self->get_ll_dev();
	my $old_size = $ll_dev->getsize64();
	$ll_dev->resize($size);
	my $new_size = $ll_dev->getsize64();

	# This function can be called after ll_dev has already been
	# resized, don't wait long for an update on size.
	my $tries = 0;
	while ($old_size == $new_size) {
		select(undef, undef, undef, .1);
		$new_size = $ll_dev->getsize64();

		$tries++;
		if ($tries > 10) {
			last;
		}
	}

	my $keyfile = $self->get_keyfile();

	my $txt = '';
	popen3([
			[ qw/gpg --quiet --batch --yes --no-tty --decrypt/, $keyfile ],
			[ qw/cryptsetup resize/, $self->get_path(), qw/--key-file -/ ]
		],
		undef, \$txt, \$txt);
	
	my $rc = $?;
	if (($rc >> 8) != 0) {
		$self->throw($txt);
	}
}

sub snapshot
{
	require MIME::Base64;
	require JSON;

	my ($self, %args) = @_;

	my $keyfile = $self->get_keyfile();

	my $snapshot_name = ZHive::Device::Disk::_snapshot_name(%args, name => $self->{name});
	my $snapshot_file = _snapshot_path() . "/$snapshot_name.json";

	my $ll_dev = $self->get_ll_dev();

	my $snapshot = $ll_dev->snapshot(%args);

	my $ret;
	if ($args{clone}) {
		_write_conf($snapshot->get_path());
		_lukslog($self->get_name() . "->" . $snapshot->get_name(), $self->get_uuid(), 'clone');

		$ret = __PACKAGE__->new(name => $snapshot->get_name());
	}
	else {
		my $base64_key;
		if (open(my $fh, '<', $keyfile)) {
			local $/;
			my $key = <$fh>;
			close($fh);

			$base64_key = MIME::Base64::encode_base64($key, '');
		}
		else {
			$self->throw("Failed to open keyfile for " . $self->get_name());
		}

		my %hash = (
			keyfile => $keyfile,
			key => $base64_key,
			ll_dev => $snapshot
		);

		zhive_write($snapshot_file, JSON::to_json(\%hash, { pretty => 1, convert_blessed => 1 }));

		$ret = ZHive::Device::Disk::DM::LUKS::Snapshot->new(name => $snapshot_name, ll_dev => $snapshot);
	}

	return $ret;
}

sub add_from_snapshot
{
	my ($class, $opts, $new_name) = @_;

	my $ll_dev_snap_path = ZHive::Device::Disk::get_snapshot_path(
		date => $opts->{date}, tag => $opts->{tag}, path => $opts->{config}->{ll_dev});

	# Now we can get the snapshot and create a snapshot of it to $new_name
	my $ll_dev = ZHive::Device::Disk->detect(path => $ll_dev_snap_path);
	my $snapshot = $ll_dev->snapshot(name => $new_name);

	_write_conf($snapshot->get_path());

	return $class->new(name => $new_name);
}

sub delete
{
	my $self = shift;

	$self->deactivate();

	my $ll_dev = $self->get_ll_dev();
	my $ll_dev_name = $ll_dev->get_name();

	my $json_file = ZHive::Config->paths->gpg->config_dir() . "$ll_dev_name.json";
	if (-e $json_file) {
		unlink($json_file);
	}

	_lukslog($self->get_name(), $self->get_uuid(), 'delete');

	return $ll_dev->delete();
}

sub get_mapper_name
{
	my $self = shift;

	my $mapper_name = $self->{path};
	$mapper_name =~ s!^.*/!!;
	return $mapper_name;
}

sub get_ll_dev
{
	my $self = shift;

	# If there is a block device active, then we can get the ll_dev from dmsetup table.
	if (-b $self->{path}) {
		my @table = $self->dm_table();
		$self->{ll_dev} = ZHive::Device::Disk->detect(major_minor => $table[0]->[6]);
	}
	# If there is no block device active and we have ll_dev populated, return ll_dev.
	elsif ($self->{ll_dev}) {
		return $self->{ll_dev};
	}
	else {
		$self->{ll_dev} = $self->_get_ll_dev_json();
	}

	return $self->{ll_dev};
}

sub _get_ll_dev_json
{
	my $self = shift;

	my $name = $self->get_name();
	my $conf = ZHive::Config->paths->gpg->config_dir() . "/$name.json";
	if (! -e $conf) {
		$self->throw("_get_ll_dev_json: $name" .
			" is not open and there is no config file $conf! No way to determine ll_dev.");
	}

	my $json = read_json($conf);
	if (! defined($json->{ll_dev})) {
		$self->throw("Missing ll_dev from configuration file.");
	}

	return ZHive::Device::Disk->detect(path => $json->{ll_dev});
}

sub pre_attach
{
	my ($self, $vm) = @_;

	if ($vm->is_active()) {
		return 1 if $self->is_active();
		my $ll_dev = $self->get_ll_dev();
		$ll_dev->pre_attach($vm);
		$self->activate();
	}

	return $self->SUPER::pre_attach($vm);
}

sub post_detach
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();

	return $self->deactivate() && $ll_dev->post_detach();
}

sub get_uuid
{
	my $self = shift;

	my $ll_dev = $self->get_ll_dev();
	my $ll_dev_is_active = $ll_dev->is_active();

	$ll_dev->activate(force => 1) if not $ll_dev_is_active;

	my $path = $ll_dev->get_path();
	my $uuid = popen(qw!cryptsetup luksUUID!, $path);
	chomp($uuid);

	$ll_dev->deactivate() if not $ll_dev_is_active;

	if (! $uuid || $uuid =~ "does not exist or access denied") {
		$self->throw("Failed to get luksUUID from ll_dev $path");
	}

	return $uuid;
}

sub get_keyfile
{
	my $self = shift;

	my $uuid = $self->get_uuid();

	return ZHive::Config->paths->gpg->key_dir() . "$uuid.gpg";
}

sub get_config
{
	require JSON;

	my $self = shift;

	my $name = $self->get_name();
	my $conf = ZHive::Config->paths->gpg->config_dir() . "$name.json";

	my $fh;
	if (! open($fh, '<', $conf)) {
		$self->throw("Failed to open config file");
	}

	local $/;
	my $content = <$fh>;
	close($fh);

	return JSON::from_json($content);
}

sub _write_conf
{
	require JSON;

	my $ll_dev_path = shift;

	my $ll_dev_name = $ll_dev_path;
	$ll_dev_name =~ s!^.+/!!g;

	my $config_dir = ZHive::Config->paths->gpg->config_dir();
	if (! -d $config_dir) {
		zhive_mkdir($config_dir);
	}

	my $conf = "$config_dir/$ll_dev_name.json";
	zhive_write($conf, JSON::to_json({ ll_dev => $ll_dev_path }, { pretty => 1 }));

	return 1;
}

sub _is_ll_dev_luks
{
	my $ll_dev_path = shift;

	system(qw!cryptsetup isLuks!, $ll_dev_path);
	my $ret = $?;
	if (($? >> 8) == 0) {
		return 1;
	}

	return 0;
}

sub _lukslog
{
	my ($name, $uuid, $note) = @_;

	my $date = ZHive::Date->new();

	my $logfile = '/var/lib/zhive/shared/luks/log';

	# Use POSIX::sigaction with SA_RESTART cleared so SIGALRM reliably
	# interrupts blocking DLM and shared filesystem calls. Log writes
	# are best-effort and must not hold the DLM lock indefinitely.
	my $old_action = POSIX::SigAction->new();
	POSIX::sigaction(SIGALRM,
		POSIX::SigAction->new(sub { die "luks_log_timeout\n" }, undef, 0),
		$old_action);
	alarm(30);

	my $l = ZHive::Lock::DLM->new(name => 'luks_log');
	my $locked;

	try {
		$l->lock();
		$locked = 1;

		my $fh = zhive_open('>>', $logfile);
		print $fh "$date: $note $name ($uuid)\n";
		close($fh);
	};
	catch {
		undef($@);
	};

	alarm(0);
	POSIX::sigaction(SIGALRM, $old_action);

	$l->unlock() if $locked;

	return 1;
}

sub _get_cryptsetup_opts
{
	my ($out, $err);
	popen3([ qw(cryptsetup --help) ], undef, \$out, \$err);
	chomp($out);

	my %opts;

	my @lines = split("\n", $out);
	foreach my $line (@lines) {
		if ($line =~ m!\s+(?:-(\w), )?--([\w_-]+)=?(\w+)?!) {
			my ($alt, $opt, $val) = ($1, $2, $3);

			# Skip options that are not useful for cryptsetup
			next if $opt eq 'help';
			next if $opt eq 'usage';
			next if $opt eq 'version';

			if ($val) {
				$opts{$opt} = {
					type => 'variable',
					value => $val,
					alt => $alt
				};
				if ($alt) {
					$opts{$alt} = {
						type => 'variable',
						value => $val,
						alt => $opt
					};
				}
			}
			else {
				$opts{$opt} = {
					type => 'flag',
					alt => $alt
				};
				if ($alt) {
					$opts{$alt} = {
						type => 'flag',
						alt => $opt
					};
				}
			}
		}
	}

	return \%opts;
}

sub _snapshot_path
{
	my $path = ZHive::Config->paths->snapshots() . 'luks/';

	if (! -d $path) {
		zhive_mkdir($path);
	}

	return $path;
}

1;
__END__

=head1 NAME

ZHive::Device::Disk::DM::LUKS - Manage a DM LUKS object


=head1 SYNOPSIS

    use ZHive::Device::Disk::DM::LUKS;

    my $luks = ZHive::Device::Disk::DM::LUKS->new(path => I<$path>);
    $luks->activate();


=head2 Parent

L<ZHive::Device::Disk::DM>


=head2 Methods

=over 4

=item my @luks = ZHive::Device::Disk::DM::LUKS->list(I<%filters>);

Returns an array of L<ZHive::Device::Disk::DM::LUKS> objects given the provided filters.

For filters that support groups, you can prepend '@' to the name to
denote that it is a group (e.g. name => [ '@group1' ]). '@all' is the group
containing everything, which works for B<all> filters whether or not
they support groups. You can also negate an argument to a filter by
prepending '^' to the argument (e.g. name => [ '^foo' ] or name => [
'^@group1' ]). Arguments also support regex (e.g. name => ['/name\d+/'])

Filters:

=over 4

=item B<name> => [ 'I<name1>'[, 'I<name2>', ...] ]

Filters volumes based on the array of names. Supports groups

=item B<orphans> I<0>|I<1>

Returns snapshots that are not in any VM snapshots. Defaults to I<0>

=item B<snap_date> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_min> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_date_max> I<date>

$date must be a L<ZHive::Date> or L<ZHive::Date::Partial> object

=item B<snap_tag> I<tag>

Returns only snapshots with the provided tag

=item B<snap_name> I<name>

This is the name of a volume without the date and tag

=back


=item $luks = ZHive::Device::Disk::DM::LUKS->format(I<$ll_dev>, I<%opts>);

Takes a ZHive::Device::Disk* object, luksFormats it. Returns a
L<ZHive::Device::Disk::DM::LUKS> object on success, throws on failure.

Available options are:

=over 4

=item B<gpg_user> I<name>

Passed to gpg as --local-user and --recipient. Defaults to
ZHive::Config->gpg->default_user()

=item B<force> I<1>|I<0>

Force luksFormat, even if data is detected on I<$ll_dev> or it has been
luksFormatted previously. All data on I<$ll_dev> will be lost. Defaults
to 0.

=back

See L<ZHive::Config> under "luks" for additional cryptsetup options. See
L<cryptsetup> for option details.


=item $luks->add_password(I<$password>);

Add the password I<$password> to $luks


=item $luks->activate();

Unlock $luks as /dev/mapper/$luks->{name}-luks. Activates lower level
devices prior to unlocking the volume.


=item $luks->deactivate();

Lock $luks and then deactivate the lower level devices.


=item $luks->resize(I<$size>);

Resize the lower level device and then resize $luks.


=item $luks->snapshot(I<%opts>);

Snapshot the lower level device of $luks.

Options:

=over 4

=item B<clone> I<1>|I<0>

If specified, the key file is copied in addition to snapshotting the
lower level device. Defaults to 0.

=back

Other options will vary depending on what lower level device you are
working with. See perldoc for ZHive::Device::Disk::*


=item my $luks = ZHive::Device::Disk::DM::LUKS->add_from_snapshot(I<$opts>, I<$name>);

Creates a L<ZHive::Device::Disk::DM::LUKS> object from a snapshot.

Arguments:

=over 4

=item B<name> I<$name>

Name of the new L<ZHive::Device::Disk::DM::LUKS> object.

=back

Options:

=over 4

=item B<date>

The date of the snapshot. This is a L<ZHive::Date> object.

=item B<tag>

The tag of the snapshot.

=item B<config>

The config hashref of the snapshot.

=back


=item $luks->delete();

Delete $luks and any associated key and configuration files. This will
also delete its lower level device.


=item my $uuid = $luks->get_uuid();

Returns the UUID of the L<ZHive::Device::Disk::DM::LUKS> object.


=item my $keyfile = $luks->get_keyfile();

Returns the keyfile of the L<ZHive::Device::Disk::DM::LUKS> object.


=item my $config = $luks->get_config();

Returns a hashref of the config of the L<ZHive::Device::Disk::DM::LUKS> object.


=item my $mapper_name = $luks->get_mapper_name();

Returns the DM name of $luks.


=item my $ll_dev = $luks->get_ll_dev();

Returns the lower level device of $luks.


=item $luks->pre_attach(I<$vm>);

Prepare $luks to be attached to I<$vm>


=item $luks->post_detach();

Deactivate $luks and run post_detach on the lower level device.


=back

See L<ZHive::Device::Disk::DM> for more available methods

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

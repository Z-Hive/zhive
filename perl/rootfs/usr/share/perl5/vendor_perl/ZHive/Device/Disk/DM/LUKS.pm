# Copyright (C) 2014-2017 eWheeler, Inc. <https://www.linuxglobal.com/>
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

use ZHive::Config;
use ZHive::Common;
use ZHive::Exception;

use File::Copy;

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

		if (! defined($args{keyfile})) {
			$args{keyfile} = ZHive::Config->paths->gpg->key_dir() . "$name.gpg";
		}
		$args{path} = "/dev/mapper/$args{name}-luks";
	}
	else {
		$args{name} = $args{path};
		$args{name} =~ s!^.*/!!; # basename
		$args{name} =~ s!-luks$!!;

		$args{keyfile} = ZHive::Config->paths->gpg->key_dir() . "$args{name}.gpg";
	}

	my $self = $class->SUPER::new(%args);

	$self->get_ll_dev();

	return $self;
}

sub format
{
	require JSON;

	my ($class, $ll_dev, %opts) = @_;

	if (! $ll_dev) {
		throw("Missing required argument ZHive::Device::Disk object.");
	}
	if (! ref($ll_dev)) {
		throw("'$ll_dev' is not a ZHive::Device::Disk object.");
	}
	if (ref($ll_dev) !~ m!^ZHive::Device::Disk!) {
		throw("'" . ref($ll_dev) ."' is not a ZHive::Device::Disk object.");
	}

	$ll_dev->activate();

	my $ll_dev_name = $ll_dev->get_name();
	my $ll_dev_path = $ll_dev->get_path();

	if (! -b $ll_dev_path) {
		$ll_dev->deactivate();
		throw("$ll_dev_path does not exist, cannot format.");
	}

	if (! $opts{force}) {
		my $dev_info = popen(qw/file --special-files --brief --dereference/, $ll_dev_path);
		chomp($dev_info);

		if ($dev_info ne "data") {
			$ll_dev->deactivate();
			throw("Device $ll_dev_path has content! Refusing to format without specifying force.");
		}
	}

	# Build path to key file and verify it doesn't exist unless force is specified
	my $key_file = ZHive::Config->paths->gpg->key_dir() . "/$ll_dev_name.gpg";
	if (! $opts{force} && -e $key_file) {
		$ll_dev->deactivate();
		throw("Key file for $ll_dev_name already exists! Refusing to rewrite without specifying force.");
	}
	else {
		unlink($key_file);
	}

	my $user = $opts{gpg_user};
	$user //= ZHive::Config->gpg->default_user();
	if (! defined($user)) {
		$ll_dev->deactivate();
		throw("Could not determine GPG Agent user. Pass gpg_user or define gpg->default_user in zhive.conf.");
	}

	_setup_agent_env();

	my ($out, $err);
	popen3([ [ qw(dd if=/dev/urandom bs=1024 count=1) ], [ qw(base64 --wrap=0) ],
			[ qw(gpg --quiet --batch --encrypt --local-user), $user, '--recipient', $user, '--output', $key_file ] ],
		undef, \$out, \$err);
	my $rc = $?;

	if (($rc >> 8) != 0) {
		$ll_dev->deactivate();
		throw("Failed to generate key for $ll_dev_name: $err");
	}

	my $conf_opts = ZHive::Config->luks()->{config_hash};
	# use_random is a flag, so delete it unless it is set to 1.
	if (! $conf_opts->{'use_random'}) {
		delete($conf_opts->{'use_random'});
	}

	my %format_opts;
	my @format_opts;
	foreach my $opt (keys(%$conf_opts)) {
		# Let %opts override configured options.
		$format_opts{$opt} = $opts{$opt};
		$format_opts{$opt} //= $conf_opts->{$opt};

		if (defined($format_opts{$opt})) {
			my $o = $opt;
			# It's easier to use hash keys that have
			# underscores, but the options use dashes so
			# convert underscores to dashes.
			$o =~ s/_/-/g;

			push(@format_opts, "--$o");

			# If the option is 'use-random', it is just a
			# flag and doesn't take an argument, so don't push
			# the argument onto the options list.
			if ($o ne 'use-random') {
				push(@format_opts, $format_opts{$opt});
			}
		}
	}

	popen3([ [qw(gpg --quiet --batch --no-tty --decrypt), $key_file ],
			[ qw(cryptsetup luksFormat --force-password), @format_opts, $ll_dev_path, '-' ] ],
		undef, \$out, \$err);
	$rc = $?;

	if (($rc >> 8) != 0) {
		$ll_dev->deactivate();
		throw("Failed to luksFormat $ll_dev_name: $err");
	}

	my $conf = ZHive::Config->paths->gpg->config_dir() . "$ll_dev_name.json";
	if (open(my $fh, '>', $conf)) {
		print $fh JSON::to_json({ ll_dev => $ll_dev_path }, { pretty => 1 });
		close($fh);
	}
	else {
		$ll_dev->deactivate();
		throw("Failed to write to configuration file $conf: $!");
	}

	$ll_dev->deactivate();
	return $class->new(path => "/dev/mapper/$ll_dev_name-luks");
}

sub add_password
{
	my ($self, $password) = @_;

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
	popen3([ [ qw/gpg --quiet --batch --yes --no-tty --decrypt/, $self->{keyfile} ],
			[ qw/cryptsetup luksAddKey --key-file -/, $self->get_ll_dev()->get_path(), $r ] ],
		undef, \$out, \$err);
	my $rc = $?;

	waitpid($pid, 0);
	close($r);

	if (($rc >> 8) != 0) {
		$out //= '';
		$err //= '';
		$self->throw("Failed to add password: $out $err");
	}

	return 1;
}

sub activate
{
	my $self = shift;

	if (-b $self->get_path()) {
		return 1;
	}

	if (! -f $self->{keyfile}) {
		throw("Keyfile '$self->{keyfile}' does not exist!");
	}

	my $ll_dev = $self->get_ll_dev();
	if (! $ll_dev) {
		$self->throw("Failed to get lower level device.");
	}
	$ll_dev->activate();

	_setup_agent_env();

	my @options;
	my $help_out;
	popen3([ qw/cryptsetup --help/ ], undef, \$help_out, undef);

	foreach my $opt ('--allow-discards', '--perf-same_cpu_crypt', '--perf-submit_from_crypt_cpus') {
		if (index($help_out, $opt) != -1) {
			push(@options, $opt);
		}
	}

	my $ll_dev_path = $ll_dev->get_path();

	my ($out, $err);
	popen3([
			[ qw/gpg --quiet --batch --yes --no-tty --decrypt/, $self->{keyfile} ],
			[ qw/cryptsetup luksOpen/, @options, $ll_dev_path, $self->get_mapper_name(),
				qw/--key-file -/ ]
		],
		undef, \$out, \$err);

	my $rc = $?;
	if (($rc >> 8) != 0) {
		$self->throw("Failed to unlock $ll_dev_path: $err");
	}

	return 1;
}

sub deactivate
{
	my $self = shift;

	if (-b $self->get_path()) {
		my ($out, $err, $rc);

		popen3([ qw!cryptsetup luksClose!, $self->get_path() ], undef, \$out, \$err);
		$rc = $?;

		if (($rc >> 8) != 0) {
			$self->throw("Failed to close LUKS volume: $err");
		}
	}

	my $ll_dev = $self->get_ll_dev();
	if (! $ll_dev) {
		$self->throw("Failed to get lower level device.");
	}
	$ll_dev->deactivate();

	return 1;
}

sub resize
{
	my ($self, $size) = @_;

	my $ll_dev = $self->get_ll_dev();
	my $old_size = $ll_dev->getsize64();
	$ll_dev->resize($size);

	while ($old_size <= $ll_dev->getsize64()) {
		select(undef, undef, undef, .1);
	}

	my $txt = '';
	popen3([ qw/cryptsetup resize/, $self->get_path() ], undef, \$txt, \$txt);

	if (($? >> 8) != 0) {
		$self->throw($txt);
	}
}

sub snapshot
{
	my ($self, %opts) = @_;

	if ($opts{clone}) {
		my $path = ZHive::Config->paths->gpg->key_dir();
		my $src = "$path/" . $self->get_name() . ".gpg";
		my $dst = "$path/$opts{name}.gpg";
		if (! copy($src, $dst)) {
			$self->throw("Failed to copy GPG key: $!", data => { source => "$src", dest => "$dst" });
		}
	}

	my $ll_dev = $self->get_ll_dev();
	return $ll_dev->snapshot(%opts);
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

	# If there is no block device active and we have ll_dev populated, do nothing.
	return $self->{ll_dev} if $self->{ll_dev};

	# If there is a block device active, then we can get the ll_dev from dmsetup table.
	if (-b $self->{path}) {
		my @table = $self->dm_table();
		$self->{ll_dev} = ZHive::Device::Disk->detect(major_minor => $table[0]->[6]);
	}
	else {
		my $conf = ZHive::Config->paths->gpg->config_dir() . $self->get_name() . ".json";
		if (! -e $conf) {
			$self->throw("get_ll_dev: " . $self->get_name() .
				" is not open and there is no config file! No way to determine ll_dev.");
		}

		my $json = read_json($conf);
		if (! defined($json->{ll_dev})) {
			$self->throw("Missing ll_dev from configuration file.");
		}

		$self->{ll_dev} = ZHive::Device::Disk->detect(path => $json->{ll_dev});
	}

	return $self->{ll_dev};
}

sub pre_attach
{
	my ($self, $vm) = @_;

	if ($vm->is_active()) {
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

sub _setup_agent_env
{
	my $daemon_file = ZHive::Config->gpg->daemon_file();

	if (! -e $daemon_file) {
		throw("No daemon file found. Is the GPG agent running?");
	}

	my $daemon_info;
	if (open(my $fh, '<', $daemon_file)) {
		$daemon_info = <$fh>;
		close($fh);

		if (defined($daemon_file) && $daemon_info =~ m!(GPG_AGENT_INFO)=([^;]+);!) {
			$ENV{$1} = $2;
		}
		else {
			throw("Failed to get GPG_AGENT_INFO");
		}
	}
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

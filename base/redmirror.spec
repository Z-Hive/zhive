Name: redmirror
Summary: eWheeler, Inc. Redmirror Virtual Environment
Version: 1.0.1
Group: Application
License: Restricted
Release: 2015.11.04.10.55.36
Prefix: /
BuildRoot: %{_tmppath}/%{name}-%{version}-%{release}-root-%(%{__id_u} -n)
Requires: pacemaker
Requires: corosync
Requires: pcs
Requires: drbd84-utils
Requires: perl
Requires: qemu-kvm
Requires: libvirt
Requires: libvirt-daemon
Requires: libqb
Requires: lsof
Requires: device-mapper
AutoReqProv: no
BuildArch: noarch

%description


%build
cp /usr/src/redmirror-git/base/redmirror.tar %{_builddir}/archive.tar

%install
mkdir -p $RPM_BUILD_ROOT/
mv archive.tar $RPM_BUILD_ROOT/archive.tar
cd $RPM_BUILD_ROOT/
tar -xf $RPM_BUILD_ROOT/archive.tar
rm $RPM_BUILD_ROOT/archive.tar

%clean
rm -fr $RPM_BUILD_ROOT

%files
/lib/ocf/resource.d/ewheelerinc/
/etc/redmirror/
/etc/redmirror/vm-luks-keys/
/etc/redmirror/start-stop-scripts/
/etc/redmirror/post-start.d/
/etc/redmirror/pre-start.d/
/etc/redmirror/vm-luks-volumes/
/etc/redmirror/pre-stop.d/
/etc/redmirror/bin/
/etc/redmirror/post-stop.d/
%attr(-, root, root) /lib/systemd/system/redmirror.service
%attr(-, root, root) /lib/ocf/resource.d/ewheelerinc/vm-drbd
%attr(-, root, root) /usr/bin/vm-start
%attr(-, root, root) /usr/bin/drbd-watch
%attr(-, root, root) /usr/bin/vm-resize-vol
%attr(-, root, root) /usr/bin/vm-manage
%attr(-, root, root) /usr/bin/drbd-add
%attr(-, root, root) /usr/bin/drbd-resize
%attr(-, root, root) /usr/bin/drbd-import
%attr(-, root, root) /usr/bin/vm-stop
%attr(-, root, root) /usr/bin/vm-migrate-all
%attr(-, root, root) /usr/bin/vm-migrate
%attr(-, root, root) /etc/init.d/redmirror
%attr(-, root, root) /etc/redmirror/start-stop-scripts/drbd-git
%attr(-, root, root) /etc/redmirror/bin/vm-start
%attr(-, root, root) /etc/redmirror/bin/drbd-watch
%attr(-, root, root) /etc/redmirror/bin/vm-resize-vol
%attr(-, root, root) /etc/redmirror/bin/vm-manage
%attr(-, root, root) /etc/redmirror/bin/drbd-add
%attr(-, root, root) /etc/redmirror/bin/drbd-resize
%attr(-, root, root) /etc/redmirror/bin/drbd-import
%attr(-, root, root) /etc/redmirror/bin/vm-stop
%attr(-, root, root) /etc/redmirror/bin/vm-migrate-all
%attr(-, root, root) /etc/redmirror/bin/vm-migrate
%attr(-, root, root) /etc/redmirror/redmirror.conf
%config(noreplace) /etc/redmirror/redmirror.conf

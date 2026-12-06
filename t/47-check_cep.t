#!/usr/bin/env perl

use warnings;
use strict;
use Test::More;

BEGIN {
    use lib('t');
    require TestUtils;
    import TestUtils;
    use FindBin;
    use lib "$FindBin::Bin/lib/lib/perl5";
}

# Runs the check_cep plugin (Playwright in a rootless podman container) as the
# site user against the Thruk login page of a test site and expects to find the
# version of the installed omd package there ("OMD 5.80-labs-edition").
#
# Environment:
#   CHECK_CEP_PLUGIN   path of the plugin. Default: look in the usual plugin directories of OMD.
#   CHECK_CEP_IMAGE    container image. Default: ghcr.io/lausser/check_cep:<plugin version>
#   CHECK_CEP_PREPARE  set to 1 to let this test prepare the host as root (subuid/subgid range for
#                      the site user, linger, cgroup delegation). Only for throw-away test
#                      machines. Without it the host is used as it is.

plan( skip_all => 'Root permissions required' ) unless $> == 0;
plan( skip_all => 'podman is not installed' )   unless -x '/usr/bin/podman';

my $plugin_src = $ENV{'CHECK_CEP_PLUGIN'};
if(!$plugin_src) {
    for my $dir (qw|/omd/versions/default/lib/monitoring-plugins /omd/versions/default/lib/nagios/plugins|) {
        if(-x "$dir/check_cep") { $plugin_src = "$dir/check_cep"; last; }
    }
}
plan( skip_all => 'check_cep plugin not found, set CHECK_CEP_PLUGIN' ) unless($plugin_src && -x $plugin_src);

my($cep_version) = (`$plugin_src --version 2>&1` // '') =~ m/check_cep\s+(\S+)/mx;
plan( skip_all => 'cannot run '.$plugin_src ) unless $cep_version;
my $image = $ENV{'CHECK_CEP_IMAGE'} || 'ghcr.io/lausser/check_cep:'.$cep_version;

##################################################
# create our test site
my $omd_bin = TestUtils::get_omd_bin();
my $site    = TestUtils::create_test_site() or TestUtils::bail_out("no further testing without site");
my $root    = "/omd/sites/$site";
my $host    = "localhost";
my $service = "Thruk_Version";

# the login page only exists with cookie authentication
TestUtils::test_command({ cmd => $omd_bin." config $site set THRUK_COOKIE_AUTH on" });
TestUtils::test_command({ cmd => $omd_bin." config $site set DEFAULT_GUI thruk" });

# The container cannot reach 127.0.0.1 of the host. Let the apache of the site listen on the
# external address and talk to it directly (the apache of the system may redirect to https).
my $ip = TestUtils::get_external_ip();
TestUtils::test_command({ cmd => $omd_bin." config $site set APACHE_TCP_ADDR $ip" });
my $port = { cmd => $omd_bin." config $site show APACHE_TCP_PORT", like => '/^\d+$/' };
TestUtils::test_command($port);
chomp($port->{'stdout'});
my $url = "http://$ip:".$port->{'stdout'}."/$site/thruk/cgi-bin/login.cgi";

TestUtils::test_command({ cmd => $omd_bin." start $site" }) or TestUtils::bail_out("No need to test check_cep without proper startup");
TestUtils::wait_for_file("$root/tmp/run/live") or TestUtils::bail_out("No need to test check_cep without livestatus connection");

# the version which has to be shown on the page
my $ver = { cmd => $omd_bin." version -b $site", like => '/^\S+$/' };
TestUtils::test_command($ver);
my $omd_version = $ver->{'stdout'};
chomp($omd_version);
isnt($omd_version, '', "installed omd version: $omd_version");

# Thruk writes the date of a snapshot version with separators: 5.81.20261204-x -> 5.81~2026-12-04-x
my $shown = $omd_version;
$shown =~ s/^(\d+\.\d+)\.(\d{4})(\d{2})(\d{2})/$1~$2-$3-$4/mx;
diag("the page is expected to show: OMD $shown");

# without a session the login form is delivered (with status 401). Fetch the html only, the
# apache of the site does not hand out the static files to other addresses than 127.0.0.1.
TestUtils::test_command({ cmd => "/usr/bin/curl -s $url", like => '/OMD\s+'.quotemeta($shown).'/' });

##################################################
# host preparation, see CHECK_CEP_PREPARE
if($ENV{'CHECK_CEP_PREPARE'}) {
    my $uid = (getpwnam($site))[2];
    # first free range behind all ranges which are already given out
    my $start = 100000;
    for my $file (qw|/etc/subuid /etc/subgid|) {
        open(my $fh, '<', $file) or next;
        while(<$fh>) {
            my($u, $s, $c) = split(/:/mx);
            $start = $s + $c if(defined $c && $s + $c > $start);
        }
        close($fh);
    }
    my $end = $start + 65535;
    TestUtils::test_command({ cmd => "/usr/sbin/usermod --add-subuids $start-$end --add-subgids $start-$end $site" });
    TestUtils::test_command({ cmd => "/usr/bin/loginctl enable-linger $site" });
    TestUtils::test_command({ cmd => "/bin/mkdir -p /etc/systemd/system/user\@.service.d" });
    TestUtils::test_command({ cmd => "/bin/sh -c \"printf '[Service]\\nDelegate=cpu memory pids\\n' > /etc/systemd/system/user\@.service.d/omd-check_cep.conf\"" });
    TestUtils::test_command({ cmd => "/usr/bin/systemctl daemon-reload" });
    TestUtils::test_command({ cmd => "/usr/bin/systemctl restart user\@$uid.service", sleep => 3 });
}

##################################################
# plugin, test files and image
my $plugin = "$root/local/lib/nagios/plugins/check_cep";
TestUtils::test_command({ cmd => "/bin/mkdir -p $root/local/lib/nagios/plugins" });
TestUtils::test_command({ cmd => "/bin/cp $plugin_src $plugin" });
TestUtils::test_command({ cmd => "/bin/chmod 755 $plugin" });
my $tests = "$root/etc/check_cep/tests/$host/$service";
TestUtils::test_command({ cmd => "/bin/mkdir -p $tests" });
TestUtils::test_command({ cmd => "/bin/cp -r t/data/check_cep/thruk-version/. $tests/" });
TestUtils::test_command({ cmd => "/bin/chown -R $site: $root/etc/check_cep $root/local/lib/nagios/plugins" });

TestUtils::test_command({ cmd => "/bin/su - $site -c 'podman pull -q $image'", errlike => '/.*/' });

##################################################
# the check: the page shows the installed version
my $check = "$plugin --host-name $host --service-description $service --image $image"
          . " --probe-location test --test-source local --result-dest local"
          . " --test-artifact $tests --result-dir $root/var/check_cep/%h/%s/%t --timeout 120"
          . " --environ THRUK_URL=$url";
TestUtils::test_command({
    cmd     => "/bin/su - $site -c '$check --environ EXPECTED_VERSION=$shown'",
    like    => '/^OK - test '.$service.' succeeded/m',
    errlike => '/.*/',
});

# and it can fail: a version which is not installed must not be found
TestUtils::test_command({
    cmd     => "/bin/su - $site -c '$check --environ EXPECTED_VERSION=0.0.not-installed'",
    exit    => 2,
    like    => '/^CRITICAL - test '.$service.' failed/m',
    errlike => '/.*/',
});

##################################################
# undo the host preparation before the site user disappears
if($ENV{'CHECK_CEP_PREPARE'}) {
    TestUtils::test_command({ cmd => "/usr/bin/loginctl disable-linger $site" });
    TestUtils::test_command({ cmd => "/bin/rm -f /etc/systemd/system/user\@.service.d/omd-check_cep.conf" });
    TestUtils::test_command({ cmd => "/usr/bin/systemctl daemon-reload" });
}
TestUtils::remove_test_site($site);
done_testing();

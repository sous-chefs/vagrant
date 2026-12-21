# frozen_string_literal: true
#
# Cookbook:: vagrant
# Resource:: install
# Copyright:: 2018 Sous Chefs
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

unified_mode true
provides :vagrant

property :checksum, [String, nil]
property :url, [String, nil]
property :version, String, default: '2.4.9'
property :appimage, [true, false], default: false
property :appimage_file, String, default: '/usr/local/bin/vagrant'
property :plugins, Array, default: []
property :plugin_user, [String, nil]
property :plugin_password, [String, nil], sensitive: true

action_class do
  include Vagrant::Cookbook::Helpers

  def platform_ca_bundle
    return '/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem' if platform_family?('fedora')

    platform_family?('debian') ? '/etc/ssl/certs/ca-certificates.crt' : '/etc/pki/tls/certs/ca-bundle.crt'
  end

  def configure_platform_ca_bundle
    return unless platform_family?('debian', 'rhel', 'amazon', 'fedora', 'suse')

    package 'ca-certificates'
    Chef::Config[:ssl_ca_file] = platform_ca_bundle
  end

  def debian(pkg_uri, pkg_file, pkg_checksum, pkg_version)
    if install?
      configure_platform_ca_bundle

      remote_file pkg_file do
        source pkg_uri
        checksum pkg_checksum
        ssl_verify_mode :verify_peer
      end
      dpkg_package 'vagrant' do
        source pkg_file
        version pkg_version
      end
    end
    file pkg_file do
      action :delete
    end
  end

  def linux(pkg_uri, pkg_file, pkg_checksum)
    if install?
      configure_platform_ca_bundle

      package 'openssh-clients' do
        package_name 'openssh-client' if platform_family?('debian')
      end

      remote_file pkg_file do
        source pkg_uri
        checksum pkg_checksum
        ssl_verify_mode :verify_peer
      end

      archive_file pkg_file do
        destination ::File.dirname(new_resource.appimage_file)
        overwrite :auto
      end
    end
  end

  def mac_os_x(pkg_uri, pkg_checksum)
    dmg_package 'Vagrant' do
      source pkg_uri
      checksum pkg_checksum
      type 'pkg'
      package_id 'com.vagrant.vagrant'
      action :install
    end
  end

  def signed_fedora_package?
    platform_family?('fedora') && node['platform_version'].to_i >= 45 &&
      !new_resource.appimage && !new_resource.url && !new_resource.checksum
  end

  def install_signed_fedora_package
    return unless install?

    configure_platform_ca_bundle
    execute 'install signed Vagrant RPM' do
      command [
        'dnf', '-y', '--disablerepo=*',
        '--repofrompath=vagrant-hashicorp,https://rpm.releases.hashicorp.com/fedora/$releasever/$basearch/stable',
        '--setopt=vagrant-hashicorp.gpgcheck=1',
        '--setopt=vagrant-hashicorp.gpgkey=https://rpm.releases.hashicorp.com/gpg',
        'install', "vagrant-#{new_resource.version}-1.x86_64"
      ]
    end
  end

  def rhel(pkg_uri, pkg_file, pkg_checksum)
    if install?
      configure_platform_ca_bundle

      remote_file pkg_file do
        source pkg_uri
        checksum pkg_checksum
        ssl_verify_mode :verify_peer
      end
      rpm_package 'vagrant' do
        source pkg_file
      end
    end
    file pkg_file do
      action :delete
    end
  end

  def windows(pkg_uri, pkg_checksum, pkg_version)
    return unless install?

    windows_package 'Vagrant' do
      action :install
      version pkg_version
      source pkg_uri
      checksum pkg_checksum
      returns [1641, 3010]
      options '/norestart'
      # We'll do the restart through chef itself to prevent the cookbook from
      # continuing to run while the Vagrant MSI is telling Windows to reboot
      notifies :reboot_now, 'reboot[reboot_now]', :immediately
    end
    reboot 'reboot_now' do
      action :nothing
    end
  end

  def install?
    Gem::Version.new(@vagrant_version) > installed_version
  end

  def installed_version
    begin
      query = shell_out('vagrant --version').stdout.chomp
    rescue Errno::ENOENT
      query = ''
    end
    md = /^Vagrant\s+(?<version>\d+\.\d+\.\d+)/.match(query)
    md ? Gem::Version.new(md[:version]) : Gem::Version.new('0.0.0')
  end

  def plugin_value(plugin, key)
    return unless plugin.respond_to?(:key?)

    plugin[key.to_s] || plugin[key]
  end

  def plugin_name(plugin)
    return plugin unless plugin.respond_to?(:key?)

    plugin_value(plugin, :name)
  end
end

action :install do
  @vagrant_version = new_resource.version
  @appimage = new_resource.appimage
  @appimage_file = new_resource.appimage_file
  @linux_install_dir = ::File.dirname(new_resource.appimage_file)
  vagrant_url = new_resource.url || vagrant_package_uri
  vagrant_checksum = new_resource.checksum || vagrant_sha256sum unless signed_fedora_package?
  vagrant_rpm = "#{Chef::Config[:file_cache_path]}/vagrant.rpm"
  vagrant_deb = "#{Chef::Config[:file_cache_path]}/vagrant.deb"
  vagrant_generic = "#{Chef::Config[:file_cache_path]}/vagrant.zip"

  if signed_fedora_package?
    install_signed_fedora_package
  elsif @appimage
    linux(vagrant_url, vagrant_generic, vagrant_checksum)

  elsif platform_family?('debian')
    debian(vagrant_url, vagrant_deb, vagrant_checksum, @vagrant_version)

  elsif platform_family?('rhel', 'amazon', 'fedora', 'suse')
    Chef::Log.warn 'SUSE is not specifically supported by Vagrant, going to try anyway as if we were RHEL (rpm install).' if platform_family?('suse')
    Chef::Log.warn 'Amazon is not specifically supported by Vagrant, going to try anyway as if we were RHEL (rpm install).' if platform_family?('amazon')
    rhel(vagrant_url, vagrant_rpm, vagrant_checksum)

  elsif platform_family?('mac_os_x')
    mac_os_x(vagrant_url, vagrant_checksum)

  elsif platform_family?('windows')
    windows(vagrant_url, vagrant_checksum, @vagrant_version)

  else
    Chef::Log.fatal "Unsupported OS #{node['platform_family']}"
  end

  new_resource.plugins.each do |plugin|
    vagrant_plugin plugin_name(plugin) do
      env plugin_value(plugin, :env) if plugin_value(plugin, :env)
      sources plugin_value(plugin, :sources) if plugin_value(plugin, :sources)
      version plugin_value(plugin, :version) if plugin_value(plugin, :version)
      user(plugin_value(plugin, :user) || new_resource.plugin_user) if plugin_value(plugin, :user) || new_resource.plugin_user
      password(plugin_value(plugin, :password) || new_resource.plugin_password) if plugin_value(plugin, :password) || new_resource.plugin_password
      vagrant_home plugin_value(plugin, :vagrant_home) if plugin_value(plugin, :vagrant_home)
    end
  end
end

action :uninstall do
  if new_resource.appimage
    @appimage_file = new_resource.appimage_file
    FileUtils.rm(@appimage_file) if ::File.exist?(@appimage_file)
  elsif platform_family?('debian')
    dpkg_package 'vagrant' do
      action :remove
    end
  elsif platform_family?('rhel', 'amazon', 'fedora', 'suse')
    rpm_package 'vagrant' do
      action :remove
    end
  else
    package 'vagrant' do
      action :remove
    end
  end
end

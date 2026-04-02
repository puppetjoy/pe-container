class pe_container_compiler (
  String $compiler_fqdn        = lookup('pe_container_compiler::compiler_fqdn'),
  String $compiler_certname    = lookup('pe_container_compiler::compiler_certname', { default_value => $compiler_fqdn }),
  String $compiler_environment = lookup('pe_container_compiler::compiler_environment', { default_value => 'production' }),
  String $compiler_role        = lookup('pe_container_compiler::compiler_role', { default_value => 'reference' }),
  String $compiler_state_dir   = lookup('pe_container_compiler::compiler_state_dir', { default_value => '/puppet/state/compiler' }),
  String $pe_primary_host      = lookup('pe_container_compiler::pe_primary_host'),
  Integer $pe_primary_port     = Integer(lookup('pe_container_compiler::pe_primary_port', { default_value => 8140 })),
  Integer $pe_puppetdb_port    = Integer(lookup('pe_container_compiler::pe_puppetdb_port', { default_value => 8081 })),
  Integer $pe_database_port    = Integer(lookup('pe_container_compiler::pe_database_port', { default_value => 5432 })),
  String $pe_console_url       = lookup('pe_container_compiler::pe_console_url', { default_value => "https://${pe_primary_host}:443" }),
  String $pe_package_repo_url  = lookup('pe_container_compiler::pe_package_repo_url', { default_value => "https://${pe_primary_host}:${pe_primary_port}/packages/current/el-9-x86_64.repo" }),
) {
  file { [
    '/etc/puppetlabs',
    '/etc/puppetlabs/facter',
    '/etc/puppetlabs/facter/facts.d',
    '/etc/puppetlabs/puppet',
    '/var/log/puppetlabs',
    $compiler_state_dir,
  ]:
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0755',
  }

  file { '/etc/puppetlabs/puppet/puppet.conf':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('pe_container_compiler/puppet.conf.epp', {
      compiler_certname    => $compiler_certname,
      compiler_environment => $compiler_environment,
      pe_primary_host      => $pe_primary_host,
    }),
  }

  file { '/etc/puppetlabs/facter/facts.d/disconnected_compiler.txt':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => "compiler_role=${compiler_role}\ncompiler_fqdn=${compiler_fqdn}\npe_primary_host=${pe_primary_host}\npe_primary_port=${pe_primary_port}\n",
  }

  file { "${compiler_state_dir}/reference-bootstrap.txt":
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => "disconnected_compiler_reference=true\ncompiler_fqdn=${compiler_fqdn}\ncompiler_certname=${compiler_certname}\ncompiler_environment=${compiler_environment}\ncompiler_role=${compiler_role}\npe_primary_host=${pe_primary_host}\npe_primary_port=${pe_primary_port}\npe_puppetdb_port=${pe_puppetdb_port}\npe_database_port=${pe_database_port}\npe_console_url=${pe_console_url}\npe_package_repo_url=${pe_package_repo_url}\n",
  }
}

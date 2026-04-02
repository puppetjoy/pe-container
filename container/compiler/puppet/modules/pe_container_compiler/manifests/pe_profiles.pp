class pe_container_compiler::pe_profiles (
  String $compiler_certname               = lookup('pe_container_compiler::compiler_certname'),
  String $pe_primary_host                 = lookup('pe_container_compiler::pe_primary_host'),
  Integer $pe_primary_port                = Integer(lookup('pe_container_compiler::pe_primary_port', { default_value => 8140 })),
  Integer $pe_puppetdb_port               = Integer(lookup('pe_container_compiler::pe_puppetdb_port', { default_value => 8081 })),
  Integer $pe_puppetdb_sync_interval_mins = Integer(lookup('pe_container_compiler::pe_puppetdb_sync_interval_minutes', { default_value => 5 })),
) {
  class { 'puppet_enterprise':
    puppet_master_host         => $pe_primary_host,
    certificate_authority_host => $pe_primary_host,
    console_host               => $pe_primary_host,
    puppetdb_host              => [$compiler_certname, $pe_primary_host],
    pcp_broker_host            => $pe_primary_host,
  }

  class { 'puppet_enterprise::profile::master':
    ca_host                    => $pe_primary_host,
    ca_port                    => $pe_primary_port,
    certname                   => $compiler_certname,
    classifier_host            => $pe_primary_host,
    classifier_client_certname => $pe_primary_host,
    console_host               => $pe_primary_host,
    console_server_certname    => $pe_primary_host,
    console_client_certname    => $pe_primary_host,
    master_of_masters_certname => $pe_primary_host,
    file_sync_enabled          => true,
    code_manager_auto_configure => false,
    puppetdb_host              => [$compiler_certname, $pe_primary_host],
    puppetdb_port              => [$pe_puppetdb_port, $pe_puppetdb_port],
    enable_patching_service    => false,
    enable_infra_assistant     => false,
    enable_workflow_service    => false,
  }

  class { 'puppet_enterprise::profile::puppetdb':
    database_host   => $pe_primary_host,
    certname        => $compiler_certname,
    master_certname => $compiler_certname,
    rbac_host       => $pe_primary_host,
    sync_peers      => [
      {
        host                  => $pe_primary_host,
        port                  => $pe_puppetdb_port,
        sync_interval_minutes => $pe_puppetdb_sync_interval_mins,
      }
    ],
    sync_allowlist  => [$pe_primary_host],
  }
}

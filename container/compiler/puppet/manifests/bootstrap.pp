$servername = lookup('pe_container_compiler::pe_primary_host')

include pe_container_compiler
include pe_container_compiler::pe_profiles

Class['pe_container_compiler'] -> Class['pe_container_compiler::pe_profiles']

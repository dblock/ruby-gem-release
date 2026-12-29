# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/generated_sbom'
require 'fileutils'
require 'tmpdir'

RSpec.describe RubyGemRelease::GeneratedSbom::IncludedFiles do
  around { |example| Dir.mktmpdir('included-') { |directory| Dir.chdir(directory) { example.run } } }

  def write(path, document)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, document.is_a?(String) ? document : JSON.generate({ bomFormat: 'CycloneDX', specVersion: '1.6' }.merge(document)))
  end

  def read(*entries)
    described_class.new(entries).read(Dir.pwd)
  end

  def component(name, **fields)
    { type: 'library', name: name, 'bom-ref': name }.merge(fields)
  end

  def private_package = [{ name: 'cdx:npm:package:private', value: 'true' }]

  # What the components of a file become in the generated SBOM.
  def include_components(*components)
    write('a.json', { components: components })
    read('a.json').components
  end

  def refusal(document)
    write('a.json', document)
    read('a.json')
    nil
  rescue RuntimeError => e
    e.message
  end

  it 'takes the components, the one that the file describes, and their dependencies', :aggregate_failures do
    inner = component('inner', evidence: { occurrences: [{ location: '/home/me' }] }, signature: { value: 'x' }, group: nil)
    write('build/portal.cdx.json',
          { serialNumber: 'urn:uuid:1', version: 1, annotations: [{ text: 'now' }], services: [],
            metadata: { timestamp: 'now', component: component('portal', type: 'application') },
            components: [component('ms', components: [inner]), component('left')],
            dependencies: [{ ref: 'portal', dependsOn: %w[ms left] }, { ref: 'ms', dependsOn: ['inner'] }, { ref: 'ms', dependsOn: %w[left inner] }, { ref: 'left' }] })
    included = read('build/*.json')
    expect(included.references).to eq(['portal.cdx.json#portal'])
    expect(included.components).to eq(
      [{ 'bom-ref' => 'portal.cdx.json#portal', 'type' => 'application', 'name' => 'portal' },
       { 'bom-ref' => 'portal.cdx.json#ms', 'type' => 'library', 'name' => 'ms', 'components' => [{ 'type' => 'library', 'name' => 'inner', 'bom-ref' => 'portal.cdx.json#inner' }] },
       { 'bom-ref' => 'portal.cdx.json#left', 'type' => 'library', 'name' => 'left' }]
    )
    expect(included.dependencies.to_h(&:values)).to eq(
      'portal.cdx.json#left' => [], 'portal.cdx.json#ms' => %w[portal.cdx.json#inner portal.cdx.json#left], 'portal.cdx.json#portal' => %w[portal.cdx.json#left portal.cdx.json#ms]
    )
  end

  it 'reads several files with the same references, and names components without one', :aggregate_failures do
    write('b.json', { components: [{ type: 'library', name: 'musl' }, component('zlib')] })
    write('a.json', { specVersion: '1.4', metadata: { component: { type: 'file', name: 'x' } }, components: [component('zlib')] })
    included = read('b.json', '*.json')
    expect(included.components.map { |item| item['bom-ref'] }).to eq(%w[a.json#/metadata/component a.json#zlib b.json#/components/0 b.json#zlib])
    expect(included.references).to eq(%w[a.json#/metadata/component b.json#/components/0 b.json#zlib])
  end

  it 'removes the package URL of a private npm package, except of a Git dependency' do
    packages = include_components(component('a', purl: 'pkg:npm/a@1', properties: private_package), component('b', purl: 'pkg:npm/b@1?vcs_url=git', properties: private_package),
                                  component('c', purl: 'pkg:npm/c@1', properties: [{ name: 'x', value: 'true' }]))
    expect(packages.map { |package| package['purl'] }).to eq([nil, 'pkg:npm/b@1?vcs_url=git', 'pkg:npm/c@1'])
  end

  it 'merges the copies that npm lists for each directory', :aggregate_failures do
    first, second = %w[1 2].map { |value| { name: 'path', value: value } }
    copies = [component('a', scope: 'optional', properties: [first]), component('a', properties: [first, second], description: 'A')]
    expect(include_components(*copies)).to eq([{ 'bom-ref' => 'a.json#a', 'type' => 'library', 'name' => 'a', 'scope' => 'required', 'description' => 'A',
                                                 'properties' => [{ 'name' => 'path', 'value' => '1' }, { 'name' => 'path', 'value' => '2' }] }])
    optional = component('a', scope: 'optional')
    expect(include_components(optional, optional).first).to include('scope' => 'optional')
    expect(include_components(component('a'), component('a')).first).not_to include('scope')
    expect { include_components(component('a', purl: 'pkg:npm/a@1', properties: private_package), component('a', purl: 'pkg:npm/a@1')) }
      .to raise_error(/lists "a" both as a private package and as a public one; rename the private package/)
  end

  it 'removes credentials everywhere, also from references', :aggregate_failures do
    reference = 'pkg:npm/a@1.0.0?vcs_url=git%2Bhttps%3A%2F%2Fuser%3Asecret%40host%2Fa'
    package = component('a', 'bom-ref': reference, purl: reference, description: 'From https://user:secret@host/a.',
                             externalReferences: [{ type: 'vcs', url: 'https://user:se%2Fcret@host/a' }], properties: [{ 'https://user:secret@host' => 'x' }])
    write('a.json', { components: [package], dependencies: [{ ref: reference, dependsOn: [reference] }] })
    included = read('a.json')
    clean = 'pkg:npm/a@1.0.0?vcs_url=git%2Bhttps://host/a'
    expect(included.components.first).to include('bom-ref' => "a.json##{clean}", 'purl' => clean, 'description' => 'From https://host/a.', 'properties' => [{ 'https://host' => 'x' }],
                                                 'externalReferences' => [{ 'type' => 'vcs', 'url' => 'https://host/a' }])
    expect(included.dependencies).to eq([{ 'ref' => "a.json##{clean}", 'dependsOn' => ["a.json##{clean}"] }])
  end

  it 'never shows a password in an error', :aggregate_failures do
    hidden = 'https://user:sec/ret@host'
    removed = 'https://user:secret@host'
    one = component('a')
    [{ components: [component('a', purl: hidden)] }, { components: [component(hidden)] }, { components: [component('a', hidden => 1)] }, { components: [component('a', type: hidden)] },
     { components: [component('a', ref: removed)] }, { components: [component(removed), component(removed, version: '2')] }, { components: [one], dependencies: [{ ref: hidden }] },
     { components: [one], dependencies: [{ ref: removed }] }, { components: [one], removed => 1 }, { components: [one], specVersion: hidden }].each do |document|
      expect(refusal(document)).to start_with('Cannot include a.json').and(satisfy { |text| !text.match?(/sec|ret@|user:/) })
    end
    expect(refusal({ components: [component('a', purl: hidden)] })).to include('a URL of the component "a" can have a password that would be published; percent-encode')
  end

  it 'refuses a file that is not CycloneDX JSON of a known version', :aggregate_failures do
    { '{' => 'it is not JSON', "\"\xFF\"" => 'it is not JSON', '[]' => 'its specVersion is missing', '{"bomFormat":"CycloneDX","specVersion":"1.7"}' => 'its specVersion is "1.7"',
      '{"components":[],"components":[]}' => 'an object in it has a name twice',
      '{"bomFormat":"CycloneDX","specVersion":2}' => 'its specVersion is 2', (' ' * ((16 * 1024 * 1024) + 1)) => 'it is larger than 16 MiB' }.each do |text, reason|
      expect(refusal(text)).to match(/\ACannot include a\.json in the generated SBOM: .*#{Regexp.escape(reason)}\.\z/)
    end
  end

  it 'refuses what it would have to leave out or cannot read', :aggregate_failures do
    one = component('a')
    { { services: [{}] } => 'it has "services", and the library includes only components', { components: [] } => 'it lists no components', { components: {} } => 'its components are not a list',
      { components: [{ name: 'a' }] } => 'without a type or name', { components: ['a'] } => 'without a type or name', { components: [component('a', type: 'gem')] } => 'has the type "gem", which CycloneDX does not have',
      { components: [component('a', version: 1)] } => 'the version of the component "a" must be text', { components: [component('a', components: [{}])] } => 'without a type or name',
      { components: [component('a', components: 1)] } => 'the components of the component "a" must be a list', { components: [component('a', cryptoProperties: {})] } => 'cryptographic assets',
      { components: [component('a', 'bom-ref': 1)] } => 'the bom-ref 1, which must be text', { components: [component('a', 'bom-ref': '')] } => 'the bom-ref "", which must be text',
      { components: [one, component('a', version: '2')] } => 'it has the bom-ref "a" more than once',
      { components: [component('a', licenses: [{ expression: 'MIT' }, { license: { id: 'MIT' } }])] } => 'join them in one expression',
      { components: [component('a', foo: 1)] } => 'the component "a" has "foo", which CycloneDX does not have', { components: [component('a', hashes: 'x')] } => 'the hashes of the component "a" must be a list',
      { components: [component('a', scope: 'dev')] } => 'has the scope "dev", which CycloneDX does not have', { components: [one], metadata: [1] } => 'its metadata is not an object',
      { components: [component('a', description: 'x'), component('a', description: 'y')] } => 'lists "a" more than once, each time with another description',
      { components: [component('a', modelCard: { ref: 'b' })] } => 'refers to "b"' }.each do |document, reason|
      expect(refusal(document)).to include(reason)
    end
    { 1 => 'its dependencies are not a list', [1] => 'not an object', [{ ref: 'a', provides: ['a'] }] => 'cryptographic assets', [{ ref: 'a', dependsOn: ['b'] }] => 'name "b", which is none',
      [{ ref: 'a', foo: 1 }] => 'a dependency has "foo"', [{ dependsOn: ['a'] }] => 'name null, which is none' }.each { |dependencies, reason| expect(refusal({ components: [one], dependencies: dependencies })).to include(reason) }
  end

  it 'refuses files whose names cannot start distinct references', :aggregate_failures do
    ['x/a.json', 'y/a.json', 'b#c.json'].each { |path| write(path, { components: [component('a')] }) }
    expect { read('**/a.json') }.to raise_error('sbom includes two files with the name a.json. Rename one.')
    expect { read('b*') }.to raise_error('sbom includes the file b#c.json, whose name cannot have a #. Rename it.')
    expect { read('missing.json') }.to raise_error('sbom includes "missing.json", which matches no file.')
  end
end

# frozen_string_literal: true

require 'json'
require_relative 'url_credentials'

module RubyGemRelease
  class GeneratedSbom < Sbom
    # A file of the project cannot be included.
    class InvalidFile < StandardError; end

    # The components of an included file, without what is not published. Each reference starts with the file name.
    class IncludedComponents
      TYPES = %w[
        application container cryptographic-asset data device device-driver file firmware framework library
        machine-learning-model operating-system platform
      ].freeze
      TEXTS = %w[group version description scope purl author publisher copyright cpe mime-type].freeze
      LISTS = %w[authors components externalReferences hashes licenses omniborId properties swhid tags].freeze
      FIELDS = (%w[bom-ref type name supplier manufacturer swid modified pedigree evidence releaseNotes modelCard data cryptoProperties signature] + TEXTS + LISTS).freeze
      SCOPES = %w[required optional excluded].freeze
      # What npm lists differently for each directory.
      UNITED = %w[properties externalReferences].freeze
      IDENTITY = %w[bom-ref type group name version].freeze
      # The fields that hold only a URL, or a reference that is often one.
      URLS = %w[bom-ref purl url].freeze
      CRYPTOGRAPHY = 'it lists cryptographic assets, which the library does not include'
      private_constant :TYPES, :TEXTS, :LISTS, :FIELDS, :SCOPES, :UNITED, :IDENTITY, :URLS

      # The value for an error, as JSON without passwords.
      def self.show(value)
        case value
        when String then JSON.generate(UrlCredentials.remove(value, url: true))
        when nil, true, false, Numeric then JSON.generate(value)
        else 'a value that is not text'
        end
      rescue UrlCredentials::Ambiguous
        'a value that can have a password'
      end

      attr_reader :components

      # Each component is listed with its place in the file, which names one without a reference.
      def initialize(listed, file:)
        @file = file
        @known = {}
        named = listed.map { |place, component| named(published(checked(component)), place) }
        @components = without_copies(named).map { |component| prefix(component) }
      end

      # The new reference of a component that a dependency names.
      def resolve(reference)
        name = UrlCredentials.remove(reference, url: true) if reference.is_a?(String)
        @known.fetch(name) { raise InvalidFile, "its dependencies name #{show(reference)}, which is none of its components" }
      rescue UrlCredentials::Ambiguous
        raise InvalidFile, "its dependencies name #{show(reference)}, which is none of its components"
      end

      private

      def show(value)
        self.class.show(value)
      end

      def checked(component)
        raise InvalidFile, 'it has a component without a type or name' unless component.is_a?(Hash) && component.values_at('type', 'name').grep(/./).size == 2

        name, type = component.values_at('name', 'type')
        raise InvalidFile, "the component #{show(name)} has the type #{show(type)}, which CycloneDX does not have" unless TYPES.include?(type)

        check_fields!(component, show(name))
        nested(component).each { |inner| checked(inner) }
        component
      end

      # The fields themselves, and not what is in them.
      def check_fields!(component, name)
        component = component.compact
        other = (component.keys - FIELDS).first
        raise InvalidFile, "the component #{name} has #{show(other)}, which CycloneDX does not have" if other

        check_kinds!(component, name, TEXTS => [String, 'text'], LISTS => [Array, 'a list'])
        scope = component.fetch('scope', 'required')
        raise InvalidFile, "the component #{name} has the scope #{show(scope)}, which CycloneDX does not have" unless SCOPES.include?(scope)
      end

      def check_kinds!(component, name, kinds)
        kinds.each do |fields, (kind, description)|
          field = component.slice(*fields).find { |_, value| !value.is_a?(kind) }&.first
          raise InvalidFile, "the #{field} of the component #{name} must be #{description}" if field
        end
      end

      def nested(component)
        component['components'] || []
      end

      def named(component, place)
        UrlCredentials.remove(component['name'], url: true)
        { 'bom-ref' => place }.merge(clean(component))
      rescue UrlCredentials::Ambiguous
        raise InvalidFile, "a URL of the component #{show(component['name'])} can have a password that would be published; percent-encode the characters / ? # @ in the password, or remove the URL"
      end

      # Leaves out where a scanner found the component, with paths of its machine, the signature of references that
      # change, and fields that are null.
      def published(value)
        case value
        when Array then value.map { |item| published(item) }
        when Hash
          value = value.except('evidence', 'signature').compact
          (private?(value) ? value.except('purl') : value).transform_values { |item| published(item) }
        else value
        end
      end

      # npm refuses to publish the package, so its package URL would mean another one in the registry.
      # The package URL of a Git dependency has its repository, which is right for a private package too.
      def private?(component)
        return false if component['purl'].is_a?(String) && component['purl'].include?('vcs_url=')

        properties = component['properties']
        properties.is_a?(Array) && properties.any? { |property| property.is_a?(Hash) && property.values_at('name', 'value') == %w[cdx:npm:package:private true] }
      end

      def clean(value, url: false)
        case value
        when String then UrlCredentials.remove(value, url: url)
        when Array then value.map { |item| clean(item, url: url) }
        when Hash then value.to_h { |name, item| [clean(name), clean(item, url: url || URLS.include?(name))] }
        else value
        end
      end

      # npm before 11.1 lists a package once for each directory it is installed in, always with the same reference.
      # Another package with the same reference is an error later.
      def without_copies(components)
        components.group_by { |component| component.values_at(*IDENTITY) }.each_value.flat_map do |copies|
          check_private!(copies)
          copies.group_by { |copy| copy['purl'] }.each_value.map { |same| merge(same) }
        end
      end

      def check_private!(copies)
        return if copies.partition { |copy| private?(copy) }.any?(&:empty?)

        raise InvalidFile, "it lists #{show(copies.first['bom-ref'])} both as a private package and as a public one; rename the private package"
      end

      def merge(copies)
        merged = copies.map { |copy| copy.except('scope') }.reduce do |one, other|
          one.merge(other) { |field, first, second| unite(one, field, first, second) }
        end
        merged.merge('scope' => scope(copies)).compact
      end

      def unite(component, field, first, second)
        return first if first == second
        return first | second if UNITED.include?(field)

        raise InvalidFile, "it lists #{show(component['bom-ref'])} more than once, each time with another #{field}"
      end

      # A package that one place requires is required, and so is one without a scope.
      def scope(copies)
        scopes = copies.map { |copy| copy['scope'] }.uniq
        return scopes.first if scopes.size == 1

        (scopes - %w[optional excluded]).empty? ? 'optional' : 'required'
      end

      def prefix(value)
        case value
        when Array then value.map { |item| prefix(item) }
        when Hash
          check_supported!(value)
          value.to_h { |name, item| [name, name == 'bom-ref' ? reference(item) : prefix(item)] }
        else value
        end
      end

      def check_supported!(object)
        raise InvalidFile, CRYPTOGRAPHY if object.key?('cryptoProperties')
        raise InvalidFile, "it has a component that refers to #{show(object['ref'])}, and the library includes only references in dependencies" if object.key?('ref')

        raise InvalidFile, 'it has a component with a license expression and other licenses; join them in one expression' if mixed?(object['licenses'])
      end

      # CycloneDX 1.7 allows this, but the earlier versions do not.
      def mixed?(licenses)
        licenses.is_a?(Array) && licenses.size > 1 && licenses.any? { |license| license.is_a?(Hash) && license.key?('expression') }
      end

      def reference(value)
        raise InvalidFile, "it has the bom-ref #{show(value)}, which must be text" unless value.is_a?(String) && !value.empty?
        raise InvalidFile, "it has the bom-ref #{show(value)} more than once" if @known.key?(value)

        @known[value] = "#{@file}##{value}"
      end
    end
  end
end

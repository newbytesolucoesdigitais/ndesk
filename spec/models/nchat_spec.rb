# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe Nchat do
  describe '.enabled?' do
    it 'follows the setting', :aggregate_failures do
      expect(described_class).not_to be_enabled

      Setting.set('nchat_integration', true)

      expect(described_class).to be_enabled
    end

    it 'sees a change of another process at once', :aggregate_failures do
      Setting.set('nchat_integration', true)
      switch_nchat_off_elsewhere

      expect(Setting.get('nchat_integration')).to be(true)
      expect(described_class).not_to be_enabled
    end

    it 'is false without the setting' do
      Setting.find_by(name: 'nchat_integration').destroy!

      expect(described_class).not_to be_enabled
    end
  end
end

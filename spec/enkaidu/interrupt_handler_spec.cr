require "../spec_helper"
require "../../src/enkaidu/interrupt_handler"

Spectator.describe Enkaidu::InterruptHandler do
  it "is not active or interrupted initially" do
    handler = Enkaidu::InterruptHandler.new
    expect(handler.active?).to be_false
    expect(handler.interrupted?).to be_false
    expect(handler.depth).to eq(0)
    expect(handler.trigger!).to be_false
  end

  it "tracks turn depth and clears interrupted flag only when outermost turn ends" do
    handler = Enkaidu::InterruptHandler.new

    handler.begin_turn
    expect(handler.active?).to be_true
    expect(handler.depth).to eq(1)

    # Nested turn (e.g. sub-agent)
    handler.begin_turn
    expect(handler.depth).to eq(2)

    expect(handler.trigger!).to be_true
    expect(handler.interrupted?).to be_true

    # First check! raises but keeps interrupted? true
    expect { handler.check! }.to raise_error(Enkaidu::InterruptHandler::UserInterruptError)
    expect(handler.interrupted?).to be_true

    # Inner turn ends; flag should still be set for outer turn
    handler.end_turn
    expect(handler.depth).to eq(1)
    expect(handler.interrupted?).to be_true

    expect { handler.check! }.to raise_error(Enkaidu::InterruptHandler::UserInterruptError)

    # Outer turn ends; flag should now be cleared
    handler.end_turn
    expect(handler.depth).to eq(0)
    expect(handler.active?).to be_false
    expect(handler.interrupted?).to be_false
  end

  it "does not clear interrupted flag if begin_turn is called while already active" do
    handler = Enkaidu::InterruptHandler.new
    handler.begin_turn
    expect(handler.trigger!).to be_true

    handler.begin_turn
    expect(handler.interrupted?).to be_true

    handler.end_turn
    handler.end_turn
    expect(handler.interrupted?).to be_false
  end
end

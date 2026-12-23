module TextClean
  LOOKALIKES = "АВЕКМНОРСТХаеорсух"
  LETTERS = "ABEKMHOPCTXaeopcyx"
  HIDDEN = /[\u00ad\u200b-\u200f\u2060-\u2064\ufeff]/

  module_function

  def clean(text)
    text.tr(LOOKALIKES, LETTERS).gsub(HIDDEN, "")
  end
end

module AdamasV2
  private module ExactUnionTagFold
    def self.run(tree : ScalarTree, &record : NodeRef, Bool ->) : Nil
      tree.nodes.each do |node|
        expected = node.kind.union_test_type
        next unless expected

        receiver = tree.resolve(node.children.first)
        next unless receiver.kind.union_wrap?

        variant = tree.value_type(receiver.children.first)
        next unless variant.int32? || variant.bool?
        yield node.ref, variant == expected
      end
    end
  end
end

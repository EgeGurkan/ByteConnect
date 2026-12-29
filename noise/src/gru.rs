//! The memory cells of GTCRN. tract runs them as a small network of its own for every step, and most of the
//! time goes into starting it. Here they are what they are: a few sums.

use tract_onnx::prelude::*;
use tract_onnx::tract_hir::internal::*;

#[derive(Debug, Clone, Hash)]
struct Gru {
    size: usize,
    both_ways: bool,
}

/// Puts it in the place of the one of tract.
pub fn known(onnx: &mut tract_onnx::model::Onnx) {
    onnx.op_register.insert("GRU", |_, node| {
        let text = |name: &str| {
            node.attribute.iter().find(|a| a.name == name).map(|a| a.s.clone()).unwrap_or_default()
        };
        let number =
            |name: &str| node.attribute.iter().find(|a| a.name == name).map_or(0, |a| a.i as usize);
        let direction = text("direction");
        if number("linear_before_reset") != 1
            || direction == b"reverse"
            || node.input.iter().filter(|i| !i.is_empty()).count() != 5
        {
            bail!("another kind of GRU");
        }
        Ok((
            expand(Gru { size: number("hidden_size"), both_ways: direction == b"bidirectional" }),
            vec![],
        ))
    });
}

impl Gru {
    fn ways(&self) -> usize {
        1 + self.both_ways as usize
    }
}

impl Expansion for Gru {
    fn name(&self) -> Cow<'_, str> {
        "Gru".into()
    }

    fn nboutputs(&self) -> TractResult<usize> {
        Ok(2)
    }

    fn rules<'r, 'p: 'r, 's: 'r>(
        &'s self,
        s: &mut Solver<'r>,
        inputs: &'p [TensorProxy],
        outputs: &'p [TensorProxy],
    ) -> InferenceResult {
        for t in inputs.iter().chain(outputs) {
            s.equals(&t.datum_type, f32::datum_type())?;
        }
        s.equals(&inputs[0].rank, 3)?;
        s.equals(&outputs[0].rank, 4)?;
        s.equals(&outputs[1].rank, 3)?;
        s.equals(&outputs[0].shape[0], &inputs[0].shape[0])?;
        s.equals(&outputs[0].shape[1], self.ways().to_dim())?;
        s.equals(&outputs[0].shape[2], &inputs[0].shape[1])?;
        s.equals(&outputs[0].shape[3], self.size.to_dim())?;
        s.equals(&outputs[1].shape[0], self.ways().to_dim())?;
        s.equals(&outputs[1].shape[1], &inputs[0].shape[1])?;
        s.equals(&outputs[1].shape[2], self.size.to_dim())?;
        Ok(())
    }

    fn wire(
        &self,
        prefix: &str,
        model: &mut TypedModel,
        inputs: &[OutletId],
    ) -> TractResult<TVec<OutletId>> {
        model.wire_node(prefix, self.clone(), inputs)
    }
}

impl Op for Gru {
    fn name(&self) -> Cow<'_, str> {
        "Gru".into()
    }
    op_as_typed_op!();
}

impl TypedOp for Gru {
    fn output_facts(&self, inputs: &[&TypedFact]) -> TractResult<TVec<TypedFact>> {
        let (steps, rows) = (inputs[0].shape[0].clone(), inputs[0].shape[1].clone());
        let (ways, size) = (self.ways().to_dim(), self.size.to_dim());
        Ok(tvec!(
            f32::fact([steps, ways.clone(), rows.clone(), size.clone()]),
            f32::fact([ways, rows, size])
        ))
    }
    as_op!();
}

fn line(m: &[f32], row: usize, v: &[f32]) -> f32 {
    m[row * v.len()..][..v.len()].iter().zip(v).map(|(a, b)| a * b).sum()
}

fn between(v: f32) -> f32 {
    1.0 / (1.0 + (-v).exp())
}

impl EvalOp for Gru {
    fn is_stateless(&self) -> bool {
        true
    }

    fn eval(&self, inputs: TVec<TValue>) -> TractResult<TVec<TValue>> {
        let shape = inputs[0].shape();
        let (steps, rows, wide, n) = (shape[0], shape[1], shape[2], self.size);
        let mut all = Tensor::zero::<f32>(&[steps, self.ways(), rows, n])?;
        let mut last = Tensor::zero::<f32>(&[self.ways(), rows, n])?;
        let x = inputs[0].as_slice::<f32>()?;
        let [w, r, b, first] = [1, 2, 3, 4].map(|i| inputs[i].as_slice::<f32>());
        let (w, r, b, first) = (w?, r?, b?, first?);
        let out = all.as_slice_mut::<f32>()?;
        let mut new = vec![0f32; n];
        for way in 0..self.ways() {
            let w = &w[way * 3 * n * wide..][..3 * n * wide];
            let r = &r[way * 3 * n * n..][..3 * n * n];
            let b = &b[way * 6 * n..][..6 * n];
            for row in 0..rows {
                let mut h = first[(way * rows + row) * n..][..n].to_vec();
                for k in 0..steps {
                    let step = if way == 0 { k } else { steps - 1 - k };
                    let x = &x[(step * rows + row) * wide..][..wide];
                    for i in 0..n {
                        let z = between(line(w, i, x) + line(r, i, &h) + b[i] + b[3 * n + i]);
                        let (j, l) = (n + i, 2 * n + i);
                        let q = between(line(w, j, x) + line(r, j, &h) + b[j] + b[3 * n + j]);
                        let c = (line(w, l, x) + q * (line(r, l, &h) + b[3 * n + l]) + b[l]).tanh();
                        new[i] = (1.0 - z) * c + z * h[i];
                    }
                    h.copy_from_slice(&new);
                    out[((step * self.ways() + way) * rows + row) * n..][..n].copy_from_slice(&h);
                }
                last.as_slice_mut::<f32>()?[(way * rows + row) * n..][..n].copy_from_slice(&h);
            }
        }
        Ok(tvec!(all.into_tvalue(), last.into_tvalue()))
    }
}

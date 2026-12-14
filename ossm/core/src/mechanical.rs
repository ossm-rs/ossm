/// Mechanical geometry of the linear actuator.
///
/// Used by boards to convert between physical units (mm) and motor units
/// (steps, revolutions). This is a board-level concern - the motion
/// controller and everything upstream only see mm.
#[derive(Debug, Clone)]
pub struct MechanicalConfig {
    pub pulley_teeth: u32,
    pub belt_pitch_mm: f32,
    /// Flip the sign of commanded positions. Set if the machine moves
    /// the wrong way for the installed belt orientation.
    pub reverse_direction: bool,
}

impl Default for MechanicalConfig {
    fn default() -> Self {
        Self {
            pulley_teeth: 20,
            belt_pitch_mm: 2.0,
            reverse_direction: false,
        }
    }
}

impl MechanicalConfig {
    /// mm of linear travel per motor revolution.
    pub fn mm_per_rev(&self) -> f32 {
        self.pulley_teeth as f32 * self.belt_pitch_mm
    }

    /// Steps per mm of linear travel, given the motor's steps per revolution.
    pub fn steps_per_mm(&self, steps_per_rev: u32) -> f32 {
        steps_per_rev as f32 / self.mm_per_rev()
    }

    /// Convert mm to steps.
    ///
    /// Positions in mm grow away from home. In the default orientation the
    /// motor moves away from home on negative steps, so steps are negated
    /// unless `reverse_direction` is set. Pass the same flag to
    /// `Rs485Motor::set_dir_polarity(reverse_direction)` at the motor layer
    /// so both flips move together under one flag.
    pub fn mm_to_steps(&self, mm: f64, steps_per_rev: u32) -> i32 {
        let steps = mm * self.steps_per_mm(steps_per_rev) as f64;
        let steps = if self.reverse_direction { steps } else { -steps };
        steps as i32
    }

    /// Convert steps to mm. Inverse of `mm_to_steps`.
    pub fn steps_to_mm(&self, steps: i32, steps_per_rev: u32) -> f64 {
        let mm = steps as f64 / self.steps_per_mm(steps_per_rev) as f64;
        if self.reverse_direction { mm } else { -mm }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 800 steps/rev over the default 40 mm/rev: 20 steps per mm.
    const STEPS_PER_REV: u32 = 800;

    fn config(reverse_direction: bool) -> MechanicalConfig {
        MechanicalConfig {
            reverse_direction,
            ..MechanicalConfig::default()
        }
    }

    #[test]
    fn mm_per_rev_is_teeth_times_pitch() {
        assert_eq!(config(false).mm_per_rev(), 40.0);

        let coarse = MechanicalConfig {
            pulley_teeth: 16,
            belt_pitch_mm: 3.0,
            reverse_direction: false,
        };
        assert_eq!(coarse.mm_per_rev(), 48.0);
    }

    #[test]
    fn steps_per_mm_divides_steps_per_rev_by_travel() {
        assert_eq!(config(false).steps_per_mm(STEPS_PER_REV), 20.0);
        assert_eq!(config(false).steps_per_mm(32_768), 819.2);
    }

    #[test]
    fn zero_mm_is_zero_steps() {
        assert_eq!(config(false).mm_to_steps(0.0, STEPS_PER_REV), 0);
        assert_eq!(config(true).mm_to_steps(0.0, STEPS_PER_REV), 0);
    }

    #[test]
    fn steps_are_negative_unless_reversed() {
        assert_eq!(config(false).mm_to_steps(10.0, STEPS_PER_REV), -200);
        assert_eq!(config(true).mm_to_steps(10.0, STEPS_PER_REV), 200);
    }

    #[test]
    fn steps_to_mm_undoes_the_sign() {
        assert_eq!(config(false).steps_to_mm(-200, STEPS_PER_REV), 10.0);
        assert_eq!(config(true).steps_to_mm(200, STEPS_PER_REV), 10.0);
    }

    #[test]
    fn round_trip_is_within_one_step() {
        for reverse_direction in [false, true] {
            let config = config(reverse_direction);
            let one_step_mm = 1.0 / config.steps_per_mm(STEPS_PER_REV) as f64;

            for tenth_mm in -2_000..=2_000 {
                let mm = tenth_mm as f64 / 10.0;
                let steps = config.mm_to_steps(mm, STEPS_PER_REV);
                let back = config.steps_to_mm(steps, STEPS_PER_REV);
                assert!(
                    (back - mm).abs() < one_step_mm,
                    "{mm} mm -> {steps} steps -> {back} mm (reverse: {reverse_direction})",
                );
            }
        }
    }
}

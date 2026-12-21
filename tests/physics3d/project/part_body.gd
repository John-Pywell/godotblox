extends RigidBody3D
# A rigid body that writes down what its _integrate_forces is given.

var seen := []
var change := Callable()


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if seen.size() < 12:
		seen.append([state.step, state.transform.origin, state.linear_velocity, state.angular_velocity, state.inverse_mass, state.inverse_inertia,
			state.inverse_inertia_tensor, state.center_of_mass, state.center_of_mass_local, state.total_gravity, state.total_linear_damp,
			state.total_angular_damp, state.sleeping, state.get_velocity_at_local_position(Vector3(0.3, -0.2, 0.5)), state.get_contact_count(),
			state.collision_layer, state.collision_mask, linear_velocity])
	if change.is_valid():
		change.call(self, state)

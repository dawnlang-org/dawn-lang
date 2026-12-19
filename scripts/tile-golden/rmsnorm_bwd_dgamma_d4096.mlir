cuda_tile.module @m {
  entry @rmsnorm_bwd_dgamma_d4096(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = constant <f32: 0.0> : tile<1x128xf32>
    %2 = constant <i32: 0> : tile<i32>
    %3 = constant <i32: 32> : tile<i32>
    %4 = constant <i32: 1> : tile<i32>
    %5 = for %6 in (%2 to %3, step %4) : tile<i32> iter_values(%7 = %1) -> (tile<1x128xf32>) {
      %8 = assume div_by<16>, %arg0 : tile<ptr<f32>>
      %9 = make_tensor_view %8, shape = [32, 4096], strides = [4096, 1] : tensor_view<32x4096xf32, strides=[4096, 1]>
      %10 = make_partition_view %9 : partition_view<tile=(1x128), padding_value = zero, tensor_view<32x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>
      %11, %12, %13 = get_tile_block_id : tile<i32>
      %14, %15 = load_view_tko weak %10[%6, %11] token=%0 : partition_view<tile=(1x128), padding_value = zero, tensor_view<32x4096xf32, strides=[4096, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x128xf32>, token
      %16 = addf %7, %14 rounding<nearest_even> : tile<1x128xf32>
      continue %16 : tile<1x128xf32>
    }
    %17 = reshape %5 : tile<1x128xf32> -> tile<128xf32>
    %18 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %19 = make_tensor_view %18, shape = [4096], strides = [1] : tensor_view<4096xf32, strides=[1]>
    %20 = make_partition_view %19 : partition_view<tile=(128), padding_value = zero, tensor_view<4096xf32, strides=[1]>, dim_map=[0]>
    %21, %22, %23 = get_tile_block_id : tile<i32>
    %24 = store_view_tko weak %17, %20[%21] token=%0 : tile<128xf32>, partition_view<tile=(128), padding_value = zero, tensor_view<4096xf32, strides=[1]>, dim_map=[0]>, tile<i32> -> token
    return
  }
}

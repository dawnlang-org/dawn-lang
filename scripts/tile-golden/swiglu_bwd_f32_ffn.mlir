cuda_tile.module @m {
  entry @swiglu_bwd_f32_ffn(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<f32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>, %arg4: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg0 : tile<ptr<f32>>
    %2 = make_tensor_view %1, shape = [64, 3072], strides = [3072, 1] : tensor_view<64x3072xf32, strides=[3072, 1]>
    %3 = make_partition_view %2 : partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8, %9 = get_tile_block_id : tile<i32>
    %10, %11 = load_view_tko weak %3[%4, %8] token=%0 : partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x128xf32>, token
    %12 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %13 = make_tensor_view %12, shape = [64, 3072], strides = [3072, 1] : tensor_view<64x3072xf32, strides=[3072, 1]>
    %14 = make_partition_view %13 : partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>
    %15, %16 = load_view_tko weak %14[%4, %8] token=%0 : partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x128xf32>, token
    %17 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %18 = make_tensor_view %17, shape = [64, 3072], strides = [3072, 1] : tensor_view<64x3072xf32, strides=[3072, 1]>
    %19 = make_partition_view %18 : partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>
    %20, %21 = load_view_tko weak %19[%4, %8] token=%0 : partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x128xf32>, token
    %22 = negf %15 : tile<32x128xf32>
    %23 = exp %22 : tile<32x128xf32>
    %24 = constant <f32: 1.0> : tile<32x128xf32>
    %25 = addf %24, %23 rounding<nearest_even> : tile<32x128xf32>
    %26 = divf %24, %25 rounding<nearest_even> : tile<32x128xf32>
    %27 = mulf %15, %26 rounding<nearest_even> : tile<32x128xf32>
    %28 = constant <f32: 1.0> : tile<32x128xf32>
    %29 = subf %28, %26 rounding<nearest_even> : tile<32x128xf32>
    %30 = mulf %15, %29 rounding<nearest_even> : tile<32x128xf32>
    %31 = constant <f32: 1.0> : tile<32x128xf32>
    %32 = addf %31, %30 rounding<nearest_even> : tile<32x128xf32>
    %33 = mulf %26, %32 rounding<nearest_even> : tile<32x128xf32>
    %34 = mulf %10, %20 rounding<nearest_even> : tile<32x128xf32>
    %35 = mulf %34, %33 rounding<nearest_even> : tile<32x128xf32>
    %36 = mulf %10, %27 rounding<nearest_even> : tile<32x128xf32>
    %37 = assume div_by<16>, %arg3 : tile<ptr<f32>>
    %38 = make_tensor_view %37, shape = [64, 3072], strides = [3072, 1] : tensor_view<64x3072xf32, strides=[3072, 1]>
    %39 = make_partition_view %38 : partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>
    %40 = store_view_tko weak %35, %39[%4, %8] token=%0 : tile<32x128xf32>, partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    %41 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %42 = make_tensor_view %41, shape = [64, 3072], strides = [3072, 1] : tensor_view<64x3072xf32, strides=[3072, 1]>
    %43 = make_partition_view %42 : partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>
    %44 = store_view_tko weak %36, %43[%4, %8] token=%40 : tile<32x128xf32>, partition_view<tile=(32x128), padding_value = zero, tensor_view<64x3072xf32, strides=[3072, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
